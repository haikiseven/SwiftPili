import ImageIO
import Kingfisher
import PhotosUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Reusable Photo Strip

@MainActor
final class CommentPhotoStripView: UIScrollView {
    var onRemove: ((Int) -> Void)?
    var onPreview: ((ComposedPicture) -> Void)?

    private let stack = UIStackView()
    private var tiles: [PhotoTileView] = []
    private let uploadingTile = UIView()
    private let uploadingSpinner = UIActivityIndicatorView(style: .medium)
    private var renderedPictures: [ComposedPicture] = []
    private var renderedUploading = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        accessibilityLabel = String(localized: "Comment images")

        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = AppSpacing.s
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        uploadingTile.backgroundColor = .secondarySystemFill
        uploadingTile.layer.cornerRadius = AppRadius.thumbnail
        uploadingTile.layer.cornerCurve = .continuous
        uploadingTile.translatesAutoresizingMaskIntoConstraints = false
        uploadingSpinner.translatesAutoresizingMaskIntoConstraints = false
        uploadingTile.addSubview(uploadingSpinner)

        let stripHeight = heightAnchor.constraint(equalToConstant: 74)
        stripHeight.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            stripHeight,
            stack.leadingAnchor.constraint(equalTo: contentLayoutGuide.leadingAnchor, constant: AppSpacing.l),
            stack.trailingAnchor.constraint(equalTo: contentLayoutGuide.trailingAnchor, constant: -AppSpacing.l),
            stack.topAnchor.constraint(equalTo: frameLayoutGuide.topAnchor, constant: AppSpacing.s),
            stack.bottomAnchor.constraint(equalTo: frameLayoutGuide.bottomAnchor, constant: -AppSpacing.xs),
            contentLayoutGuide.heightAnchor.constraint(equalTo: frameLayoutGuide.heightAnchor),

            uploadingTile.widthAnchor.constraint(equalToConstant: 56),
            uploadingTile.heightAnchor.constraint(equalToConstant: 56),
            uploadingSpinner.centerXAnchor.constraint(equalTo: uploadingTile.centerXAnchor),
            uploadingSpinner.centerYAnchor.constraint(equalTo: uploadingTile.centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(pictures: [ComposedPicture], isUploading: Bool, isEnabled: Bool) {
        isHidden = pictures.isEmpty && !isUploading
        guard renderedPictures != pictures || renderedUploading != isUploading else {
            for tile in tiles { tile.isInteractive = isEnabled }
            return
        }
        let didAppend = !renderedPictures.isEmpty && pictures.count > renderedPictures.count
        renderedPictures = pictures
        renderedUploading = isUploading

        uploadingTile.removeFromSuperview()
        while tiles.count > pictures.count {
            tiles.removeLast().removeFromSuperview()
        }
        while tiles.count < pictures.count {
            let tile = PhotoTileView()
            tiles.append(tile)
            stack.addArrangedSubview(tile)
        }
        for (index, (tile, pic)) in zip(tiles, pictures).enumerated() {
            tile.configure(picture: pic, isEnabled: isEnabled) { [weak self] in
                self?.onPreview?(pic)
            } onRemove: { [weak self] in
                self?.onRemove?(index)
            }
        }
        if isUploading {
            stack.addArrangedSubview(uploadingTile)
            uploadingSpinner.startAnimating()
        } else {
            uploadingSpinner.stopAnimating()
        }
        if didAppend {
            layoutIfNeeded()
            setContentOffset(CGPoint(x: max(0, contentSize.width - bounds.width), y: 0), animated: false)
        }
    }
}

@MainActor
private final class PhotoTileView: UIView {
    var isInteractive: Bool = true {
        didSet {
            imageButton.isEnabled = isInteractive
            removeButton.isEnabled = isInteractive
        }
    }

    private let imageButton = UIButton(type: .custom)
    private let removeButton = UIButton(type: .system)
    private var currentURL: URL?
    private var onPreview: (() -> Void)?
    private var onRemove: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)

        imageButton.backgroundColor = .secondarySystemFill
        imageButton.imageView?.contentMode = .scaleAspectFill
        imageButton.clipsToBounds = true
        imageButton.layer.cornerRadius = AppRadius.thumbnail
        imageButton.layer.cornerCurve = .continuous
        imageButton.accessibilityLabel = String(localized: "Image preview")
        imageButton.addAction(UIAction { [weak self] _ in self?.onPreview?() }, for: .touchUpInside)
        imageButton.translatesAutoresizingMaskIntoConstraints = false

        let badgeConfig = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
            .applying(UIImage.SymbolConfiguration(paletteColors: [.white, UIColor.black.withAlphaComponent(0.65)]))
        removeButton.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration: badgeConfig), for: .normal)
        removeButton.accessibilityLabel = String(localized: "Remove image")
        removeButton.addAction(UIAction { [weak self] _ in self?.onRemove?() }, for: .touchUpInside)
        removeButton.translatesAutoresizingMaskIntoConstraints = false

        addSubview(imageButton)
        addSubview(removeButton)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 62),
            heightAnchor.constraint(equalToConstant: 62),

            imageButton.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageButton.bottomAnchor.constraint(equalTo: bottomAnchor),
            imageButton.widthAnchor.constraint(equalToConstant: 56),
            imageButton.heightAnchor.constraint(equalToConstant: 56),

            removeButton.topAnchor.constraint(equalTo: topAnchor, constant: -4),
            removeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: 4),
            removeButton.widthAnchor.constraint(equalToConstant: 28),
            removeButton.heightAnchor.constraint(equalToConstant: 28),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        picture: ComposedPicture,
        isEnabled: Bool,
        onPreview: @escaping () -> Void,
        onRemove: @escaping () -> Void
    ) {
        self.onPreview = onPreview
        self.onRemove = onRemove
        self.isInteractive = isEnabled

        let url = URL(string: picture.imgSrc.httpsURL)
        if currentURL != url {
            currentURL = url
            if let url {
                let scale = max(1, traitCollection.displayScale)
                imageButton.kf.setImage(
                    with: url,
                    for: .normal,
                    options: [
                        .processor(DownsamplingImageProcessor(size: CGSize(width: 56, height: 56))),
                        .scaleFactor(scale),
                        .backgroundDecode,
                    ]
                )
            } else {
                imageButton.kf.cancelImageDownloadTask()
                imageButton.setImage(nil, for: .normal)
            }
        }
    }
}

// MARK: - Modal Photo Picker & Preview (Pure UIKit)

@MainActor
final class CommentPhotoPickerSession: NSObject, PHPickerViewControllerDelegate {
    private let picker: PHPickerViewController
    private var completion: (([PHPickerResult]) -> Void)?
    private var isClosing = false

    init(selectionLimit: Int) {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .images
        config.selectionLimit = selectionLimit
        config.selection = .ordered
        config.preferredAssetRepresentationMode = .compatible
        picker = PHPickerViewController(configuration: config)
        super.init()
        picker.delegate = self
    }

    func present(from presenter: UIViewController, completion: @escaping ([PHPickerResult]) -> Void) {
        self.completion = completion
        presenter.present(picker, animated: true)
    }

    func cancel() {
        completion = nil
        guard !isClosing, picker.presentingViewController != nil else { return }
        isClosing = true
        picker.dismiss(animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        guard !isClosing else { return }
        isClosing = true
        if picker.presentingViewController != nil {
            picker.dismiss(animated: true) { [weak self] in self?.finish(results) }
        } else {
            finish(results)
        }
    }

    private func finish(_ results: [PHPickerResult]) {
        let callback = completion
        completion = nil
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                callback?(results)
            }
        }
    }
}

@MainActor
final class CommentModalSheetSession: NSObject, UIAdaptivePresentationControllerDelegate {
    private weak var controller: UIViewController?
    private var completion: (() -> Void)?
    private var isClosing = false

    func present(_ controller: UIViewController, from presenter: UIViewController, completion: @escaping () -> Void) {
        controller.modalPresentationStyle = .pageSheet
        self.controller = controller
        self.completion = completion
        controller.presentationController?.delegate = self
        presenter.present(controller, animated: true)
        controller.presentationController?.delegate = self
    }

    func dismiss() {
        guard !isClosing else { return }
        isClosing = true
        guard let controller, controller.presentingViewController != nil else {
            finish()
            return
        }
        controller.dismiss(animated: true) { [weak self] in self?.finish() }
    }

    func cancel() {
        completion = nil
        dismiss()
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard !isClosing else { return }
        isClosing = true
        finish()
    }

    private func finish() {
        let callback = completion
        completion = nil
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                callback?()
            }
        }
    }
}

@MainActor
final class CommentPhotoPreviewController: UIViewController {
    private let url: URL?
    private let onClose: () -> Void
    private let onRemove: () -> Void
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)

    init(url: URL?, onClose: @escaping () -> Void, onRemove: @escaping () -> Void) {
        self.url = url
        self.onClose = onClose
        self.onRemove = onRemove
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.title = String(localized: "Image preview")
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .done,
            primaryAction: UIAction { [weak self] _ in self?.onClose() }
        )
        let removeItem = UIBarButtonItem(
            title: String(localized: "Remove image"),
            primaryAction: UIAction(attributes: .destructive) { [weak self] _ in self?.onRemove() }
        )
        removeItem.tintColor = .systemRed
        navigationItem.rightBarButtonItem = removeItem

        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(imageView)
        view.addSubview(spinner)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])

        if let url {
            spinner.startAnimating()
            imageView.kf.setImage(with: url) { [weak self] _ in
                self?.spinner.stopAnimating()
            }
        }
    }
}

// MARK: - Image Preparation (Swift 6 Safe)

enum CommentUploadImage {
    struct Prepared: Sendable {
        let data: Data
        let width: Double
        let height: Double
    }

    struct SendableProvider: @unchecked Sendable {
        let provider: NSItemProvider

        init(_ provider: NSItemProvider) {
            self.provider = provider
        }
    }

    enum PreparationError: LocalizedError {
        case unreadable

        var errorDescription: String? { String(localized: "Could not read the selected image") }
    }

    private static let maximumPixelDimension = 4096

    nonisolated static func read(_ box: SendableProvider) async throws -> Data {
        let provider = box.provider
        let typeIdentifier = provider.registeredTypeIdentifiers.first(where: {
            UTType($0)?.conforms(to: .image) == true
        }) ?? (provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) ? UTType.image.identifier : nil)
        guard let typeIdentifier else { throw PreparationError.unreadable }

        if let data = try? await loadData(from: provider, typeIdentifier: typeIdentifier) {
            return data
        }
        return try await loadFileData(from: provider, typeIdentifier: typeIdentifier)
    }

    nonisolated private static func loadData(
        from provider: NSItemProvider,
        typeIdentifier: String
    ) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, error in
                if let data {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: error ?? PreparationError.unreadable)
                }
            }
        }
    }

    nonisolated private static func loadFileData(
        from provider: NSItemProvider,
        typeIdentifier: String
    ) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, error in
                guard let url else {
                    continuation.resume(throwing: error ?? PreparationError.unreadable)
                    return
                }
                do {
                    let data = try Data(contentsOf: url)
                    continuation.resume(returning: data)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    nonisolated static func prepare(_ data: Data) async throws -> Prepared {
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try autoreleasepool { try encode(data) }
        }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let prepared = try await task.value
            try Task.checkCancellation()
            return prepared
        } onCancel: {
            task.cancel()
        }
    }

    nonisolated private static func encode(_ data: Data) throws -> Prepared {
        guard let source = CGImageSourceCreateWithData(
            data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary
        ), let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
           let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
           width.doubleValue.isFinite, height.doubleValue.isFinite,
           width.doubleValue > 0, height.doubleValue > 0 else { throw PreparationError.unreadable }
        let dimension = min(Double(maximumPixelDimension), max(width.doubleValue, height.doubleValue))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(dimension))
        ]
        try Task.checkCancellation()
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw PreparationError.unreadable
        }
        try Task.checkCancellation()
        let encoded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            encoded, UTType.jpeg.identifier as CFString, 1, nil
        ) else {
            throw PreparationError.unreadable
        }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { throw PreparationError.unreadable }
        try Task.checkCancellation()
        return Prepared(data: encoded as Data, width: Double(image.width), height: Double(image.height))
    }
}

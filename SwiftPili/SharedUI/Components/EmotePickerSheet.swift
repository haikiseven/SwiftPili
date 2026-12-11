import Kingfisher
import UIKit

/// Shared in-memory lookup mapping Bilibili emote markup (e.g. `"[doge]"`) to its image URL
/// so `CommentInputTextView` can render inline sticker attachments both on pick and on draft restore.
@MainActor
final class CommentEmoteCatalog {
    static let shared = CommentEmoteCatalog()

    private var urlsByToken: [String: String] = [:]
    private var loadedAccount: (mid: Int?, revision: UInt64)?
    private var preloadTask: Task<Void, Never>?

    private init() {}

    func register(packages: [EmotePanelResult.EmotePackage], account: CommentEditingPickerReceipt) {
        if loadedAccount?.mid != account.mid || loadedAccount?.revision != account.identityRevision {
            urlsByToken.removeAll(keepingCapacity: true)
            loadedAccount = (account.mid, account.identityRevision)
        }
        for package in packages {
            guard let emotes = package.emote else { continue }
            for emote in emotes where emote.hasImage(inTextPackage: package.isTextPackage) {
                urlsByToken[emote.text] = emote.url.httpsURL
            }
        }
    }

    func register(token: String, url: String) {
        guard !token.isEmpty, !url.isEmpty else { return }
        urlsByToken[token] = url.httpsURL
    }

    func url(for token: String) -> String? {
        urlsByToken[token]
    }

    func hasLoaded(for account: CommentEditingPickerReceipt) -> Bool {
        loadedAccount?.mid == account.mid
            && loadedAccount?.revision == account.identityRevision
            && !urlsByToken.isEmpty
    }

    func preloadIfNeeded(
        account: CommentEditingPickerReceipt,
        onLoaded: @escaping @MainActor () -> Void
    ) {
        guard !hasLoaded(for: account), preloadTask == nil else { return }
        preloadTask = Task { @MainActor [weak self] in
            defer { self?.preloadTask = nil }
            guard let panel = try? await CommentAPI.getEmotePanel(),
                  let packages = panel.packages else { return }
            let nonEmpty = packages.filter { !($0.emote ?? []).isEmpty }
            self?.register(packages: nonEmpty, account: account)
            onLoaded()
        }
    }
}

/// Pure UIKit emote panel (`UIView`) docked directly into the keyboard slot of `CommentKeyboardAccessoryHost`
/// at the exact pixel height of the active system keyboard.
/// Avoids `UITextView.inputView` / `reloadInputViews()` completely so switching between the system
/// keyboard and stickers causes literally 0.0px composer height jump and 0 underlying view reloads.
@MainActor
final class CommentEmotePanelView: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    typealias Package = EmotePanelResult.EmotePackage
    typealias Emote = Package.EmoteItem

    private static var cachedAccount: (mid: Int?, revision: UInt64)?
    private static var cachedPackages: [Package]?

    private let account: CommentEditingPickerReceipt
    private let isCurrent: () -> Bool
    private let onPick: (_ token: String, _ imageURL: String?, _ previewImage: UIImage?) -> Void
    private let onDelete: () -> Void

    private var lastLayoutWidth: CGFloat = 0
    private var packages: [Package] = []
    private var selectedIndex = 0
    private var hasLoaded = false
    private var loadGeneration: UInt64 = 0
    private var loadTask: Task<Void, Never>?
    private var loadError: String?

    private let backdropView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let topEdgeHairline = UIView()
    private let collectionView: UICollectionView
    private let bottomBar = UIView()
    private let topDivider = UIView()
    private let tabsScrollView = UIScrollView()
    private let tabsStack = UIStackView()
    private let deleteDivider = UIView()
    private let deleteButton = UIButton(type: .system)
    private var tabButtons: [UIButton] = []

    private let feedbackStack = UIStackView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let statusLabel = UILabel()
    private let retryButton = UIButton(type: .system)

    init(
        account: CommentEditingPickerReceipt,
        isCurrent: @escaping () -> Bool,
        onPick: @escaping (_ token: String, _ imageURL: String?, _ previewImage: UIImage?) -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.account = account
        self.isCurrent = isCurrent
        self.onPick = onPick
        self.onDelete = onDelete

        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .vertical
        self.collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)

        super.init(frame: .zero)
        backgroundColor = .clear
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        loadTask?.cancel()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            loadCatalogIfNeeded()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width > 0, abs(bounds.width - lastLayoutWidth) > 0.5 {
            lastLayoutWidth = bounds.width
            collectionView.collectionViewLayout.invalidateLayout()
        }
    }

    func matches(account other: CommentEditingPickerReceipt) -> Bool {
        account.mid == other.mid && account.identityRevision == other.identityRevision
    }

    func cancelLoading() {
        loadGeneration &+= 1
        loadTask?.cancel()
        loadTask = nil
    }

    private var lifetimeIsCurrent: Bool {
        let revision = AccountManager.shared.identityRevision
        let mid = AuthManager.shared.dedeUserID.flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
        return account.identityRevision == revision && account.mid == mid && isCurrent()
    }

    // MARK: - Setup

    private func setupViews() {
        backdropView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(backdropView)

        topEdgeHairline.backgroundColor = UIColor.separator.withAlphaComponent(0.35)
        topEdgeHairline.translatesAutoresizingMaskIntoConstraints = false
        addSubview(topEdgeHairline)

        collectionView.backgroundColor = .clear
        collectionView.scrollsToTop = false
        collectionView.alwaysBounceVertical = true
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(EmoteGridCell.self, forCellWithReuseIdentifier: EmoteGridCell.reuseIdentifier)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(collectionView)

        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bottomBar)

        topDivider.backgroundColor = UIColor.separator.withAlphaComponent(0.45)
        topDivider.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.addSubview(topDivider)

        tabsScrollView.scrollsToTop = false
        tabsScrollView.showsHorizontalScrollIndicator = false
        tabsScrollView.contentInsetAdjustmentBehavior = .never
        tabsScrollView.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.addSubview(tabsScrollView)

        tabsStack.axis = .horizontal
        tabsStack.alignment = .center
        tabsStack.spacing = AppSpacing.xs
        tabsStack.isLayoutMarginsRelativeArrangement = true
        tabsStack.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: 0, leading: AppSpacing.s, bottom: 0, trailing: AppSpacing.xs
        )
        tabsStack.translatesAutoresizingMaskIntoConstraints = false
        tabsScrollView.addSubview(tabsStack)

        deleteDivider.backgroundColor = UIColor.separator.withAlphaComponent(0.45)
        deleteDivider.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.addSubview(deleteDivider)

        var deleteConfig = UIButton.Configuration.plain()
        deleteConfig.image = UIImage(systemName: "delete.left")
        deleteConfig.preferredSymbolConfigurationForImage = .init(pointSize: 18, weight: .medium)
        deleteConfig.baseForegroundColor = .label
        deleteButton.configuration = deleteConfig
        deleteButton.accessibilityLabel = String(localized: "Backspace")
        deleteButton.accessibilityIdentifier = "commentEmotes.backspace"
        deleteButton.addAction(UIAction { [weak self] _ in
            guard let self, self.lifetimeIsCurrent else { return }
            self.onDelete()
        }, for: .touchUpInside)
        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.addSubview(deleteButton)

        feedbackStack.axis = .vertical
        feedbackStack.alignment = .center
        feedbackStack.spacing = AppSpacing.s
        feedbackStack.translatesAutoresizingMaskIntoConstraints = false

        spinner.hidesWhenStopped = true

        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .secondaryLabel
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0

        var retryCfg = UIButton.Configuration.filled()
        retryCfg.cornerStyle = .capsule
        retryCfg.baseBackgroundColor = .biliAccent
        retryCfg.baseForegroundColor = .white
        retryCfg.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 18, bottom: 7, trailing: 18)
        let retryFont = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .semibold)
        retryCfg.attributedTitle = AttributedString(String(localized: "Retry"), attributes: AttributeContainer([.font: retryFont]))
        retryButton.configuration = retryCfg
        retryButton.addAction(UIAction { [weak self] _ in
            guard let self, self.lifetimeIsCurrent else { return }
            self.loadError = nil
            self.loadCatalogIfNeeded(force: true)
        }, for: .touchUpInside)

        [spinner, statusLabel, retryButton].forEach(feedbackStack.addArrangedSubview)
        addSubview(feedbackStack)

        NSLayoutConstraint.activate([
            backdropView.leadingAnchor.constraint(equalTo: leadingAnchor),
            backdropView.trailingAnchor.constraint(equalTo: trailingAnchor),
            backdropView.topAnchor.constraint(equalTo: topAnchor),
            backdropView.bottomAnchor.constraint(equalTo: bottomAnchor),

            topEdgeHairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            topEdgeHairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            topEdgeHairline.topAnchor.constraint(equalTo: topAnchor),
            topEdgeHairline.heightAnchor.constraint(equalToConstant: AppStroke.hairlineWidth),

            bottomBar.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor),
            bottomBar.heightAnchor.constraint(equalToConstant: 44),

            topDivider.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor),
            topDivider.topAnchor.constraint(equalTo: bottomBar.topAnchor),
            topDivider.heightAnchor.constraint(equalToConstant: AppStroke.hairlineWidth),

            deleteButton.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -AppSpacing.s),
            deleteButton.topAnchor.constraint(equalTo: bottomBar.topAnchor),
            deleteButton.bottomAnchor.constraint(equalTo: bottomBar.bottomAnchor),
            deleteButton.widthAnchor.constraint(equalToConstant: 44),

            deleteDivider.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor),
            deleteDivider.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            deleteDivider.widthAnchor.constraint(equalToConstant: AppStroke.hairlineWidth),
            deleteDivider.heightAnchor.constraint(equalToConstant: 18),

            tabsScrollView.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor),
            tabsScrollView.trailingAnchor.constraint(equalTo: deleteDivider.leadingAnchor, constant: -AppSpacing.xs),
            tabsScrollView.topAnchor.constraint(equalTo: bottomBar.topAnchor),
            tabsScrollView.bottomAnchor.constraint(equalTo: bottomBar.bottomAnchor),

            tabsStack.leadingAnchor.constraint(equalTo: tabsScrollView.contentLayoutGuide.leadingAnchor),
            tabsStack.trailingAnchor.constraint(equalTo: tabsScrollView.contentLayoutGuide.trailingAnchor),
            tabsStack.topAnchor.constraint(equalTo: tabsScrollView.contentLayoutGuide.topAnchor),
            tabsStack.bottomAnchor.constraint(equalTo: tabsScrollView.contentLayoutGuide.bottomAnchor),
            tabsStack.heightAnchor.constraint(equalTo: tabsScrollView.frameLayoutGuide.heightAnchor),

            collectionView.topAnchor.constraint(equalTo: topEdgeHairline.bottomAnchor),
            collectionView.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),

            feedbackStack.centerXAnchor.constraint(equalTo: collectionView.centerXAnchor),
            feedbackStack.centerYAnchor.constraint(equalTo: collectionView.centerYAnchor),
            feedbackStack.widthAnchor.constraint(lessThanOrEqualTo: collectionView.widthAnchor, constant: -AppSpacing.l * 2),
        ])
    }

    // MARK: - Loading

    func loadCatalogIfNeeded(force: Bool = false) {
        guard lifetimeIsCurrent else {
            updateFeedback()
            return
        }
        if !force, hasLoaded, !packages.isEmpty {
            updateFeedback()
            return
        }
        if !force,
           let cachedAccount = Self.cachedAccount,
           cachedAccount.mid == account.mid,
           cachedAccount.revision == account.identityRevision,
           let cached = Self.cachedPackages {
            packages = cached
            hasLoaded = true
            CommentEmoteCatalog.shared.register(packages: cached, account: account)
            rebuildTabs()
            collectionView.reloadData()
            updateFeedback()
            return
        }
        guard loadTask == nil else { return }
        loadError = nil
        updateFeedback()

        loadGeneration &+= 1
        let generation = loadGeneration
        loadTask = Task { [weak self] in
            defer {
                if let self, self.loadGeneration == generation {
                    self.loadTask = nil
                    self.updateFeedback()
                }
            }
            do {
                let panel = try await CommentAPI.getEmotePanel()
                guard let self, !Task.isCancelled, self.loadGeneration == generation, self.lifetimeIsCurrent else { return }
                if let received = panel.packages {
                    let nonEmpty = received.filter { !($0.emote ?? []).isEmpty }
                    self.packages = nonEmpty
                    self.selectedIndex = 0
                    self.hasLoaded = true
                    Self.cachedAccount = (self.account.mid, self.account.identityRevision)
                    Self.cachedPackages = nonEmpty
                    CommentEmoteCatalog.shared.register(packages: nonEmpty, account: self.account)
                    self.rebuildTabs()
                    self.collectionView.reloadData()
                } else {
                    self.loadError = String(localized: "Could not load stickers")
                }
            } catch {
                guard let self, !Task.isCancelled, self.loadGeneration == generation, self.lifetimeIsCurrent else { return }
                if !(error is CancellationError), (error as? BiliError)?.isCancellation != true {
                    self.loadError = error.localizedDescription
                }
            }
        }
        updateFeedback()
    }

    private func updateFeedback() {
        let isLoading = loadTask != nil
        if isLoading {
            feedbackStack.isHidden = false
            spinner.startAnimating()
            statusLabel.isHidden = true
            retryButton.isHidden = true
        } else if let loadError {
            feedbackStack.isHidden = false
            spinner.stopAnimating()
            statusLabel.text = loadError
            statusLabel.isHidden = false
            retryButton.isHidden = false
        } else if hasLoaded, packages.isEmpty {
            feedbackStack.isHidden = false
            spinner.stopAnimating()
            statusLabel.text = String(localized: "No stickers available")
            statusLabel.isHidden = false
            retryButton.isHidden = true
        } else {
            feedbackStack.isHidden = true
            spinner.stopAnimating()
        }
    }

    private func rebuildTabs() {
        tabButtons.forEach { $0.removeFromSuperview() }
        tabButtons.removeAll()

        for index in packages.indices {
            let button = UIButton(type: .system)
            button.tag = index
            button.addAction(UIAction { [weak self] _ in
                guard let self, self.lifetimeIsCurrent, self.packages.indices.contains(index) else { return }
                self.selectedIndex = index
                self.refreshTabStyles()
                self.collectionView.setContentOffset(.zero, animated: false)
                self.collectionView.reloadData()
            }, for: .touchUpInside)
            button.heightAnchor.constraint(equalToConstant: 34).isActive = true
            tabsStack.addArrangedSubview(button)
            tabButtons.append(button)
        }
        refreshTabStyles()
    }

    private func refreshTabStyles() {
        let accent = UIColor.biliAccent
        for (index, button) in tabButtons.enumerated() {
            guard packages.indices.contains(index) else { continue }
            let package = packages[index]
            let isSelected = index == selectedIndex
            var config = UIButton.Configuration.plain()
            config.title = package.text ?? "\(package.id)"
            config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
            config.baseForegroundColor = isSelected ? accent : .secondaryLabel
            config.background.backgroundColor = isSelected ? accent.withAlphaComponent(0.14) : .clear
            config.background.cornerRadius = 17
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var attrs = incoming
                attrs.font = UIFont.preferredFont(forTextStyle: .footnote)
                return attrs
            }
            button.configuration = config
            button.isSelected = isSelected
        }
    }

    // MARK: - UICollectionViewDataSource & Delegate

    private var activePackage: Package? {
        packages.indices.contains(selectedIndex) ? packages[selectedIndex] : nil
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        activePackage?.emote?.count ?? 0
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: EmoteGridCell.reuseIdentifier,
            for: indexPath
        ) as? EmoteGridCell,
              let package = activePackage,
              let emotes = package.emote,
              emotes.indices.contains(indexPath.item) else {
            return UICollectionViewCell()
        }
        cell.configure(
            emote: emotes[indexPath.item],
            isTextPackage: package.isTextPackage,
            isLarge: package.usesLargeStickerGrid
        )
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard lifetimeIsCurrent,
              let package = activePackage,
              let emotes = package.emote,
              emotes.indices.contains(indexPath.item) else { return }
        let emote = emotes[indexPath.item]
        let hasImage = emote.hasImage(inTextPackage: package.isTextPackage)
        let imageURL = hasImage ? emote.url.httpsURL : nil
        let previewImage = hasImage
            ? (collectionView.cellForItem(at: indexPath) as? EmoteGridCell)?.renderedImage
            : nil
        onPick(emote.text, imageURL, previewImage)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        insetForSectionAt section: Int
    ) -> UIEdgeInsets {
        UIEdgeInsets(top: AppSpacing.m, left: AppSpacing.l, bottom: AppSpacing.m, right: AppSpacing.l)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        minimumInteritemSpacingForSectionAt section: Int
    ) -> CGFloat {
        10
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        minimumLineSpacingForSectionAt section: Int
    ) -> CGFloat {
        12
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        let usableWidth = max(1, collectionView.bounds.width - AppSpacing.l * 2)
        let spacing: CGFloat = 10
        guard let package = activePackage else { return CGSize(width: 48, height: 48) }

        if package.isTextPackage {
            let columns = max(2, Int(floor((usableWidth + spacing) / (96 + spacing))))
            let width = floor((usableWidth - spacing * CGFloat(columns - 1)) / CGFloat(columns))
            return CGSize(width: max(84, width), height: 44)
        } else if package.usesLargeStickerGrid {
            let columns = max(3, Int(floor((usableWidth + spacing) / (68 + spacing))))
            let width = floor((usableWidth - spacing * CGFloat(columns - 1)) / CGFloat(columns))
            return CGSize(width: max(60, width), height: 74)
        } else {
            let columns = max(5, Int(floor((usableWidth + spacing) / (46 + spacing))))
            let width = floor((usableWidth - spacing * CGFloat(columns - 1)) / CGFloat(columns))
            return CGSize(width: max(44, width), height: 44)
        }
    }
}

// MARK: - Emote Cell

@MainActor
private final class EmoteGridCell: UICollectionViewCell {
    static let reuseIdentifier = "CommentEmoteGridCell"

    var renderedImage: UIImage? {
        imageView.isHidden ? nil : imageView.image
    }

    private let imageView = UIImageView()
    private let textLabel = UILabel()
    private let aliasLabel = UILabel()
    private var imageHeightConstraint: NSLayoutConstraint!
    private var imageWidthConstraint: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.cornerCurve = .continuous

        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(imageView)

        textLabel.font = .preferredFont(forTextStyle: .footnote)
        textLabel.adjustsFontForContentSizeCategory = true
        textLabel.adjustsFontSizeToFitWidth = true
        textLabel.minimumScaleFactor = 0.5
        textLabel.textAlignment = .center
        textLabel.textColor = .label
        textLabel.numberOfLines = 1
        textLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(textLabel)

        aliasLabel.font = .preferredFont(forTextStyle: .caption2)
        aliasLabel.adjustsFontForContentSizeCategory = true
        aliasLabel.textAlignment = .center
        aliasLabel.textColor = .secondaryLabel
        aliasLabel.lineBreakMode = .byTruncatingTail
        aliasLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(aliasLabel)

        imageWidthConstraint = imageView.widthAnchor.constraint(equalToConstant: 34)
        imageHeightConstraint = imageView.heightAnchor.constraint(equalToConstant: 34)

        NSLayoutConstraint.activate([
            imageView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            imageView.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: 4),
            imageView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor).withPriority(.defaultLow),
            imageWidthConstraint,
            imageHeightConstraint,

            aliasLabel.topAnchor.constraint(equalTo: imageView.bottomAnchor, constant: 2),
            aliasLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 4),
            aliasLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -4),
            aliasLabel.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -4),

            textLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 6),
            textLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -6),
            textLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageView.kf.cancelDownloadTask()
        imageView.image = nil
        textLabel.text = nil
        aliasLabel.text = nil
    }

    func configure(emote: EmotePanelResult.EmotePackage.EmoteItem, isTextPackage: Bool, isLarge: Bool) {
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = emote.meta?.alias ?? emote.text

        let showsTextOnly = isTextPackage || emote.url.isEmpty || emote.type == 4
        if showsTextOnly {
            imageView.isHidden = true
            aliasLabel.isHidden = true
            textLabel.isHidden = false
            textLabel.text = emote.text
            contentView.backgroundColor = isTextPackage ? .tertiarySystemFill : .clear
            contentView.layer.cornerRadius = isTextPackage ? AppRadius.control : 0
        } else {
            textLabel.isHidden = true
            imageView.isHidden = false
            let side: CGFloat = isLarge ? 50 : 34
            imageWidthConstraint.constant = side
            imageHeightConstraint.constant = side

            let alias = emote.meta?.alias?.trimmingCharacters(in: .whitespacesAndNewlines)
            aliasLabel.text = isLarge ? alias : nil
            aliasLabel.isHidden = !isLarge || (alias?.isEmpty ?? true)
            contentView.backgroundColor = isLarge ? .tertiarySystemFill : .clear
            contentView.layer.cornerRadius = isLarge ? AppRadius.card : 0

            if let url = URL(string: emote.url.httpsURL) {
                let scale = max(1, traitCollection.displayScale)
                imageView.kf.setImage(
                    with: url,
                    options: [
                        .processor(DownsamplingImageProcessor(size: CGSize(width: side, height: side))),
                        .scaleFactor(scale),
                        .backgroundDecode,
                    ]
                )
            }
        }
    }
}

private extension NSLayoutConstraint {
    func withPriority(_ priority: UILayoutPriority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}

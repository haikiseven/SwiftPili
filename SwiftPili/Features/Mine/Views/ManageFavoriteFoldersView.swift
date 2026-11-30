import SwiftUI
import UIKit

struct FavoriteFolderEditorSheet: View {
    enum Mode: Identifiable {
        case create
        case edit(FavoriteFolderResult.FavoriteFolder)

        var id: String {
            switch self {
            case .create: "create"
            case .edit(let folder): "edit:\(folder.id)"
            }
        }
    }

    let mode: Mode
    let onSave: @MainActor (_ title: String, _ intro: String, _ isPrivate: Bool) async throws -> Void

    @State private var title: String
    @State private var intro: String
    @State private var isPrivate: Bool
    @State private var didEditIntro = false
    @State private var isSaving = false
    @State private var errorText: String?
    @Environment(\.dismiss) private var dismiss

    init(
        mode: Mode,
        onSave: @escaping @MainActor (_ title: String, _ intro: String, _ isPrivate: Bool) async throws -> Void
    ) {
        self.mode = mode
        self.onSave = onSave
        switch mode {
        case .create:
            _title = State(initialValue: "")
            _intro = State(initialValue: "")
            _isPrivate = State(initialValue: false)
        case .edit(let folder):
            _title = State(initialValue: folder.title)
            _intro = State(initialValue: folder.intro ?? "")
            _isPrivate = State(initialValue: folder.isPrivate)
        }
    }

    private var isDefaultFolder: Bool {
        if case .edit(let folder) = mode {
            return folder.isDefault
        }
        return false
    }

    private var navigationTitleKey: LocalizedStringKey {
        switch mode {
        case .create: "New Folder"
        case .edit: "Edit Folder"
        }
    }

    private var saveButtonKey: LocalizedStringKey {
        switch mode {
        case .create: "Create"
        case .edit: "Save Changes"
        }
    }

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSubmit: Bool {
        !trimmedTitle.isEmpty && !isSaving
    }

    var body: some View {
        NavigationStack {
            editorForm
        }
        .accentContentBoundary()
        .appAdaptiveSheet(padSizing: .form)
        .interactiveDismissDisabled(isSaving)
        .task { await prefillIntroIfNeeded() }
    }

    private var editorForm: some View {
        Form {
            Section {
                TextField("Folder Title", text: $title)
                    .disabled(isSaving)
                TextField("Description (optional)", text: $intro, axis: .vertical)
                    .lineLimit(2...5)
                    .disabled(isSaving)
                    .onChange(of: intro) { didEditIntro = true }
            }
            if !isDefaultFolder {
                Section {
                    Toggle("Private Folder", isOn: $isPrivate)
                        .disabled(isSaving)
                }
            }
        }
        .readableFormWidth(.ambientBrowse)
        .navigationTitle(navigationTitleKey)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { editorToolbar }
        .alert("Operation Failed", isPresented: errorPresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorText ?? "")
        }
    }

    @ToolbarContentBuilder
    private var editorToolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { dismiss() }
                .disabled(isSaving)
        }
        ToolbarItem(placement: .confirmationAction) {
            if isSaving {
                ProgressView()
            } else {
                Button(saveButtonKey) { submit() }
                    .fontWeight(.semibold)
                    .disabled(!canSubmit)
            }
        }
    }

    private var errorPresented: Binding<Bool> {
        Binding(
            get: { errorText != nil },
            set: { if !$0 { errorText = nil } }
        )
    }

    private func prefillIntroIfNeeded() async {
        guard case .edit(let folder) = mode, folder.intro == nil else { return }
        guard let result = try? await UserAPI.getFavoriteContent(mediaId: folder.id, pn: 1, ps: 1),
              !Task.isCancelled,
              !didEditIntro,
              let fetchedIntro = result.info?.intro,
              !fetchedIntro.isEmpty else {
            return
        }
        intro = fetchedIntro
        didEditIntro = false
    }

    private func submit() {
        let finalTitle = trimmedTitle
        let finalIntro = intro.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !finalTitle.isEmpty, !isSaving else { return }
        isSaving = true
        Task {
            do {
                try await onSave(finalTitle, finalIntro, isPrivate)
                isSaving = false
                dismiss()
            } catch {
                isSaving = false
                errorText = error.localizedDescription
            }
        }
    }
}

struct ManageFavoriteFoldersView: View {
    @State var folders: [FavoriteFolderResult.FavoriteFolder]
    @Environment(\.dismiss) private var dismiss

    @State private var editorMode: FavoriteFolderEditorSheet.Mode?
    @State private var pendingDelete: FavoriteFolderResult.FavoriteFolder?
    @State private var errorText: String?
    @State private var isWorking = false

    var body: some View {
        NavigationStack {
            folderListContent
        }
        .accentContentBoundary()
        .sheet(item: $editorMode) { mode in
            FavoriteFolderEditorSheet(mode: mode) { title, intro, isPrivate in
                try await saveFolder(mode: mode, title: title, intro: intro, isPrivate: isPrivate)
            }
        }
        .confirmationDialog(
            String(format: String(localized: "Delete “%@”?"), pendingDelete?.title ?? ""),
            isPresented: deleteDialogPresented,
            titleVisibility: .visible
        ) {
            Button("Delete Folder", role: .destructive) {
                if let folder = pendingDelete { delete(folder) }
            }
        } message: {
            Text("The folder and its saved list are removed from your account.")
        }
        .alert("Operation Failed", isPresented: errorAlertPresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorText ?? "")
        }
    }

    private var folderListContent: some View {
        ManageFavoriteFoldersCollectionView(
            folders: folders,
            isDisabled: isWorking,
            onReorder: { reordered in
                folders = reordered
                let ids = reordered.map(\.id)
                Task { await sort(ids: ids) }
            },
            onRequestEdit: { folder in
                guard !folder.isDefault else { return }
                editorMode = .edit(folder)
            },
            onRequestDelete: { folder in
                guard !folder.isDefault else { return }
                pendingDelete = folder
            }
        )
        .readableFormWidth(.ambientBrowse)
        .navigationTitle("Manage Folders")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if folders.isEmpty {
                ContentUnavailableView("No Folders", systemImage: "folder")
            }
        }
        .toolbar { manageToolbar }
    }

    @ToolbarContentBuilder
    private var manageToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Done") { dismiss() }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                editorMode = .create
            } label: {
                Image(systemName: "plus")
            }
            .disabled(isWorking)
        }
    }

    private var deleteDialogPresented: Binding<Bool> {
        Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        )
    }

    private var errorAlertPresented: Binding<Bool> {
        Binding(
            get: { errorText != nil },
            set: { if !$0 { errorText = nil } }
        )
    }

    private func saveFolder(
        mode: FavoriteFolderEditorSheet.Mode,
        title: String,
        intro: String,
        isPrivate: Bool
    ) async throws {
        isWorking = true
        defer { isWorking = false }
        switch mode {
        case .create:
            try await UserAPI.createFavoriteFolder(title: title, intro: intro, isPrivate: isPrivate)
        case .edit(let folder):
            let effectivePrivate = folder.isDefault ? folder.isPrivate : isPrivate
            try await UserAPI.editFavoriteFolder(
                mediaId: folder.id,
                title: title,
                intro: intro,
                isPrivate: effectivePrivate
            )
        }
        await resync()
    }

    private func delete(_ folder: FavoriteFolderResult.FavoriteFolder) {
        guard !folder.isDefault else { return }
        run {
            try await UserAPI.deleteFavoriteFolder(mediaId: folder.id)
        }
    }

    private func sort(ids: [Int]) async {
        do {
            try await UserAPI.sortFavoriteFolders(orderedIds: ids)
        } catch {
            errorText = error.localizedDescription
            await resync()
        }
    }

    private func run(_ mutation: @escaping () async throws -> Void) {
        isWorking = true
        Task {
            do {
                try await mutation()
            } catch {
                errorText = error.localizedDescription
            }
            await resync()
            isWorking = false
        }
    }

    private func resync() async {
        let mid = Int(AuthManager.shared.dedeUserID ?? "0") ?? 0
        if let result = try? await UserAPI.getFavorites(mid: mid) {
            folders = result.list ?? []
        }
    }
}

private struct ManageFavoriteFoldersCollectionView: View {
    let folders: [FavoriteFolderResult.FavoriteFolder]
    let isDisabled: Bool
    let onReorder: ([FavoriteFolderResult.FavoriteFolder]) -> Void
    let onRequestEdit: (FavoriteFolderResult.FavoriteFolder) -> Void
    let onRequestDelete: (FavoriteFolderResult.FavoriteFolder) -> Void

    var body: some View {
        let config = ManageFoldersConfig(
            folders: folders,
            isDisabled: isDisabled,
            onReorder: onReorder,
            onRequestEdit: onRequestEdit,
            onRequestDelete: onRequestDelete
        )
        UIKitCollectionHost(
            makeController: { ManageFavoriteFoldersController() },
            updateController: { controller in controller.update(config) }
        )
    }
}

@MainActor
private struct ManageFoldersConfig {
    let folders: [FavoriteFolderResult.FavoriteFolder]
    let isDisabled: Bool
    let onReorder: ([FavoriteFolderResult.FavoriteFolder]) -> Void
    let onRequestEdit: (FavoriteFolderResult.FavoriteFolder) -> Void
    let onRequestDelete: (FavoriteFolderResult.FavoriteFolder) -> Void
}

@MainActor
private final class ManageFavoriteFoldersController: UIKitBaseCollectionViewController {
    private var dataSource: UICollectionViewDiffableDataSource<Int, Int>?
    private var folders: [FavoriteFolderResult.FavoriteFolder] = []
    private var folderByID: [Int: FavoriteFolderResult.FavoriteFolder] = [:]
    private var isDisabled = false
    private var onReorder: ([FavoriteFolderResult.FavoriteFolder]) -> Void = { _ in }
    private var onRequestEdit: (FavoriteFolderResult.FavoriteFolder) -> Void = { _ in }
    private var onRequestDelete: (FavoriteFolderResult.FavoriteFolder) -> Void = { _ in }

    override var allowsSelectionHighlight: Bool { true }

    override func makeCollectionLayout() -> UICollectionViewLayout {
        var config = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
        config.backgroundColor = .clear
        config.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
            guard let self, !isDisabled,
                  let id = dataSource?.itemIdentifier(for: indexPath),
                  let folder = folderByID[id],
                  !folder.isDefault else {
                return nil
            }
            let deleteAction = UIContextualAction(
                style: .destructive,
                title: String(localized: "Delete Folder")
            ) { [weak self] _, _, completion in
                self?.onRequestDelete(folder)
                completion(true)
            }
            deleteAction.image = UIImage(systemName: "trash")

            let editAction = UIContextualAction(
                style: .normal,
                title: String(localized: "Edit Folder")
            ) { [weak self] _, _, completion in
                self?.onRequestEdit(folder)
                completion(true)
            }
            editAction.image = UIImage(systemName: "pencil")
            editAction.backgroundColor = UIColor(AccentStore.shared.semanticAccent)

            let swipeConfig = UISwipeActionsConfiguration(actions: [deleteAction, editAction])
            swipeConfig.performsFirstActionWithFullSwipe = false
            return swipeConfig
        }
        return UICollectionViewCompositionalLayout.list(using: config)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.dragInteractionEnabled = true
        configureDataSource()
        applySnapshot(reconfigureIDs: [])
    }

    override func shouldSelectItem(at indexPath: IndexPath) -> Bool {
        guard !isDisabled,
              let id = dataSource?.itemIdentifier(for: indexPath),
              let folder = folderByID[id] else {
            return false
        }
        return !folder.isDefault
    }

    override func didSelectItem(at indexPath: IndexPath) {
        guard !isDisabled,
              let id = dataSource?.itemIdentifier(for: indexPath),
              let folder = folderByID[id],
              !folder.isDefault else {
            return
        }
        onRequestEdit(folder)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard !isDisabled,
              let indexPath = indexPaths.first,
              let id = dataSource?.itemIdentifier(for: indexPath),
              let folder = folderByID[id],
              !folder.isDefault else {
            return nil
        }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: [
                UIAction(
                    title: String(localized: "Edit Folder"),
                    image: UIImage(systemName: "pencil")
                ) { _ in
                    self?.onRequestEdit(folder)
                },
                UIAction(
                    title: String(localized: "Delete Folder"),
                    image: UIImage(systemName: "trash"),
                    attributes: .destructive
                ) { _ in
                    self?.onRequestDelete(folder)
                },
            ])
        }
    }

    func update(_ config: ManageFoldersConfig) {
        onReorder = config.onReorder
        onRequestEdit = config.onRequestEdit
        onRequestDelete = config.onRequestDelete
        isDisabled = config.isDisabled
        collectionView.isUserInteractionEnabled = !config.isDisabled

        let changed = config.folders.map(Self.fingerprint) != folders.map(Self.fingerprint)
        guard changed else { return }

        let previousByID = folderByID
        folders = config.folders
        folderByID = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
        let reconfigureIDs = folders.compactMap { folder -> Int? in
            guard let previous = previousByID[folder.id] else { return nil }
            return Self.fingerprint(previous) == Self.fingerprint(folder) ? nil : folder.id
        }
        if isViewLoaded {
            applySnapshot(reconfigureIDs: reconfigureIDs)
        }
    }

    private static func fingerprint(_ folder: FavoriteFolderResult.FavoriteFolder) -> String {
        "\(folder.id):\(folder.title):\(folder.intro ?? ""):\(folder.mediaCount ?? -1):\(folder.attr ?? -1)"
    }

    private func configureDataSource() {
        let cellReg = UICollectionView.CellRegistration<
            ManageFolderListCell,
            FavoriteFolderResult.FavoriteFolder
        > { cell, _, folder in
            cell.configure(folder: folder)
        }

        let source = UICollectionViewDiffableDataSource<Int, Int>(
            collectionView: collectionView
        ) { [weak self] collectionView, indexPath, id in
            guard let self, let folder = folderByID[id] else { return nil }
            return collectionView.dequeueConfiguredReusableCell(using: cellReg, for: indexPath, item: folder)
        }

        source.reorderingHandlers.canReorderItem = { [weak self] _ in
            !(self?.isDisabled ?? true)
        }
        source.reorderingHandlers.didReorder = { [weak self] transaction in
            guard let self else { return }
            let orderedIDs = transaction.finalSnapshot.itemIdentifiers
            let reordered = orderedIDs.compactMap { folderByID[$0] }
            folders = reordered
            onReorder(reordered)
        }
        dataSource = source
    }

    private func applySnapshot(reconfigureIDs: [Int]) {
        guard let dataSource else { return }
        var snapshot = NSDiffableDataSourceSnapshot<Int, Int>()
        snapshot.appendSections([0])
        snapshot.appendItems(folders.map(\.id), toSection: 0)
        if !reconfigureIDs.isEmpty {
            let valid = Set(snapshot.itemIdentifiers)
            let targets = reconfigureIDs.filter { valid.contains($0) }
            if !targets.isEmpty {
                snapshot.reconfigureItems(targets)
            }
        }
        dataSource.apply(snapshot, animatingDifferences: false)
    }
}

@MainActor
private final class ManageFolderListCell: UICollectionViewListCell {
    private let folderIcon = UIKitFolderIconView(size: 24)
    private let titleLabel = UILabel()
    private let privateIconView = UIImageView(image: UIImage(systemName: "lock.fill"))
    private let defaultPill = UIView()
    private let defaultLabel = UILabel()
    private let countLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        var background = UIBackgroundConfiguration.listCell()
        background.backgroundColor = UIColor(AppFill.card)
        backgroundConfiguration = background

        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 8
        contentView.addSubview(stack)

        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.textColor = .label
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        privateIconView.tintColor = .secondaryLabel
        privateIconView.contentMode = .scaleAspectFit
        privateIconView.isHidden = true
        privateIconView.setContentCompressionResistancePriority(.required, for: .horizontal)
        privateIconView.setContentHuggingPriority(.required, for: .horizontal)

        defaultPill.backgroundColor = .tertiarySystemFill
        defaultPill.layer.cornerCurve = .continuous
        defaultPill.isHidden = true
        defaultLabel.translatesAutoresizingMaskIntoConstraints = false
        defaultLabel.text = String(localized: "Default")
        defaultLabel.textColor = .secondaryLabel
        defaultLabel.numberOfLines = 1
        defaultLabel.adjustsFontForContentSizeCategory = true
        defaultLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        defaultLabel.setContentHuggingPriority(.required, for: .horizontal)
        defaultPill.addSubview(defaultLabel)
        NSLayoutConstraint.activate([
            defaultLabel.topAnchor.constraint(equalTo: defaultPill.topAnchor, constant: 2),
            defaultLabel.bottomAnchor.constraint(equalTo: defaultPill.bottomAnchor, constant: -2),
            defaultLabel.leadingAnchor.constraint(equalTo: defaultPill.leadingAnchor, constant: 6),
            defaultLabel.trailingAnchor.constraint(equalTo: defaultPill.trailingAnchor, constant: -6),
        ])

        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        countLabel.numberOfLines = 1
        countLabel.textColor = .tertiaryLabel
        countLabel.adjustsFontForContentSizeCategory = true
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        countLabel.setContentHuggingPriority(.required, for: .horizontal)

        stack.addArrangedSubview(folderIcon)
        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(privateIconView)
        stack.addArrangedSubview(defaultPill)
        stack.addArrangedSubview(spacer)
        stack.addArrangedSubview(countLabel)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),
        ])
        accessories = [.reorder(displayed: .always)]
    }

    func configure(folder: FavoriteFolderResult.FavoriteFolder) {
        let traits = traitCollection
        folderIcon.refreshAccent()
        titleLabel.text = folder.title
        titleLabel.font = UIKitFeedFont.systemFont(textStyle: .body, traitCollection: traits)

        privateIconView.isHidden = !folder.isPrivate
        if folder.isPrivate {
            privateIconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(
                font: UIKitFeedFont.systemFont(textStyle: .caption2, weight: .semibold, traitCollection: traits)
            )
        }

        defaultPill.isHidden = !folder.isDefault
        if folder.isDefault {
            defaultLabel.font = UIKitFeedFont.systemFont(textStyle: .caption2, weight: .medium, traitCollection: traits)
            defaultPill.layer.cornerRadius = ceil(defaultLabel.font.lineHeight + 4) / 2
        }

        if let count = folder.mediaCount {
            countLabel.isHidden = false
            countLabel.text = "\(count)"
            countLabel.font = UIKitFeedFont.systemFont(
                textStyle: .caption,
                monospacedDigit: true,
                traitCollection: traits
            )
        } else {
            countLabel.isHidden = true
        }
    }
}

import SwiftUI
import UIKit

private struct FavoriteRemovalTransactionKey: TransactionKey {
    static let defaultValue: UUID? = nil
}

extension Transaction {
    var favoriteRemovalID: UUID? {
        get { self[FavoriteRemovalTransactionKey.self] }
        set { self[FavoriteRemovalTransactionKey.self] = newValue }
    }
}

struct FavoriteDetailView: View {
    let mediaId: Int
    let title: String
    var isSeason: Bool = false

    var body: some View {
        FavoriteDetailContent(mediaId: mediaId, title: title, isSeason: isSeason)
            .id("\(isSeason ? "season" : "folder"):\(mediaId)")
    }
}

private struct FavoriteDetailContent: View {
    @State private var model: FavoriteDetailViewModel
    @State private var searchText = ""
    @State private var destination: FavoriteDetailViewModel.DestinationRequest?
    @State private var pendingRemoval: FavoriteDetailViewModel.ActionRequest?
    @State private var showCleanInvalidConfirm = false
    @State private var showBatchRemoveConfirm = false
    @State private var showUnsubscribeConfirm = false
    @State private var showEditFolderSheet = false
    @State private var showSmartBatchSheet = false
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(\.dismiss) private var dismiss

    init(mediaId: Int, title: String, isSeason: Bool) {
        _model = State(
            initialValue: FavoriteDetailViewModel(
                mediaID: mediaId,
                title: title,
                isSeason: isSeason
            )
        )
    }

    private var showsInitialPlaceholder: Bool {
        model.items.isEmpty && (model.isLoading || !model.hasAttempted)
    }

    private var visibleItems: [FavoriteContentResult.FavoriteMedia] {
        model.displayedItems
    }

    private var sections: [MineLibraryRowSection] {
        let items = visibleItems
        guard !items.isEmpty else { return [] }
        let menuRevision = model.ownsFolder ? 1 : 0
        let isMenuEnabled = model.activeActionID == nil
        let cardItems = items.map { item in
            let hasMenu = hasItemMenu(item)
            let canRemove = model.actionRequest(.remove, item: item) != nil
            return MineLibraryCardItem(
                id: .string(item.resourceKey),
                title: item.title,
                sources: VideoCoverSources(widescreen: item.cover ?? ""),
                duration: item.duration ?? 0,
                subtitle: item.upper?.name,
                footer: .stats(play: item.cntInfo?.play, danmaku: item.cntInfo?.danmaku),
                isSelectable: item.isPlayableVideo,
                isUnavailable: !item.isPlayableVideo,
                statusBadge: item.isPlayableVideo ? nil : String(localized: "Unavailable"),
                statusBadgeStyle: .warning,
                hasTrailingMenu: hasMenu,
                trailingMenuAccessibilityLabel: hasMenu
                    ? String(localized: "More actions for \(item.title)")
                    : nil,
                isTrailingMenuEnabled: isMenuEnabled,
                menuRevision: menuRevision,
                allowsSwipeDelete: canRemove,
                swipeDeleteTitle: String(localized: "Remove")
            )
        }
        return [MineLibraryRowSection(id: "favorites", title: nil, items: cardItems)]
    }

    private var footerState: MineFeedFooterState {
        guard !visibleItems.isEmpty else { return .none }
        if model.isLoading {
            return .loading
        }
        if model.canRetryLoading {
            return .error(
                message: model.loadError ?? String(localized: "Load Failed"),
                retryTitle: String(localized: "Retry")
            )
        }
        return .none
    }

    var body: some View {
        let withNav = applyNavigationAndSearch(to: mainFeedBody)
        let withOverlays = applyOverlaysAndTasks(to: withNav)
        let withSheets = applySheetsAndDialogs(to: withOverlays)
        return applyAlertsAndSecondaryDialogs(to: withSheets)
    }

    @ViewBuilder
    private var mainFeedBody: some View {
        if model.isSelecting {
            selectionFeedView
        } else {
            standardFeedView
        }
    }

    private var standardFeedView: some View {
        let generation = model.publishedGeneration
        let placeholderLabel = String(format: String(localized: "Loading %@"), model.displayTitle)
        return MineLibrarySectionedFeedView(
            sections: sections,
            placeholderCount: showsInitialPlaceholder ? 6 : 0,
            placeholderLabel: placeholderLabel,
            footerState: footerState,
            onRefresh: {
                await model.refresh()
                return false
            },
            onNearEndAppear: {
                guard let lastKey = model.items.last?.resourceKey else { return }
                Task { await model.loadMore(after: lastKey, generation: generation) }
            },
            onFooterAction: {
                Task { await model.retry() }
            },
            onSelectItem: { id in
                guard case .string(let key) = id,
                      let item = model.items.first(where: { $0.resourceKey == key }),
                      let target = favoriteRouteTarget(item) else { return }
                coordinator.navigateToVideo(target)
            },
            makeTrailingMenu: { id, sourceView in
                guard case .string(let key) = id,
                      let item = model.items.first(where: { $0.resourceKey == key }) else {
                    return nil
                }
                return makeItemMenu(for: item, sourceView: sourceView)
            },
            makeContextMenu: { id in
                guard model.activeActionID == nil,
                      case .string(let key) = id,
                      let item = model.items.first(where: { $0.resourceKey == key }) else {
                    return nil
                }
                return makeItemMenu(for: item, sourceView: nil)
            },
            onSwipeDelete: { id in
                guard case .string(let key) = id,
                      let item = model.items.first(where: { $0.resourceKey == key }),
                      let request = model.actionRequest(.remove, item: item) else {
                    return
                }
                model.startAction(request)
            }
        )
    }

    private var selectionFeedView: some View {
        let items = visibleItems
        let generation = model.publishedGeneration
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(items, id: \.resourceKey) { item in
                    selectionRow(item)
                        .onAppear {
                            if item.resourceKey == model.items.last?.resourceKey {
                                Task { await model.loadMore(after: item.resourceKey, generation: generation) }
                            }
                        }
                    Divider()
                        .padding(.leading, 52)
                }
                if model.isLoading, !items.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                }
            }
            .frame(maxWidth: LibraryRowMetrics.maximumContentWidth)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 16)
        }
    }

    private func selectionRow(_ item: FavoriteContentResult.FavoriteMedia) -> some View {
        let isSelected = model.selectedResourceKeys.contains(item.resourceKey)
        let isSelectable = item.isVideo
        return Button {
            guard isSelectable else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            model.toggleSelection(for: item)
        } label: {
            selectionRowContent(item, isSelected: isSelected, isSelectable: isSelectable)
        }
        .buttonStyle(.plain)
        .disabled(!isSelectable || model.activeActionID != nil)
    }

    private func selectionRowContent(
        _ item: FavoriteContentResult.FavoriteMedia,
        isSelected: Bool,
        isSelectable: Bool
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(
                    isSelected
                        ? AnyShapeStyle(Color.biliAccent)
                        : AnyShapeStyle(isSelectable ? Color.secondary : Color.secondary.opacity(0.35))
                )
                .frame(width: 28)

            selectionRowThumbnail(item)

            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .opacity(item.isPlayableVideo ? 1.0 : 0.6)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if let upperName = item.upper?.name, !upperName.isEmpty {
                    Text(upperName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                selectionRowMeta(item)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, AppSpacing.l)
        .padding(.vertical, 10)
        .background(isSelected ? Color.biliAccent.opacity(0.08) : Color.clear)
        .contentShape(Rectangle())
    }

    private func selectionRowThumbnail(_ item: FavoriteContentResult.FavoriteMedia) -> some View {
        VideoCoverImage(
            sources: VideoCoverSources(widescreen: item.cover ?? ""),
            width: 124
        )
        .opacity(item.isPlayableVideo ? 1.0 : 0.58)
        .videoCoverFrame(cornerRadius: AppRadius.thumbnail)
        .overlay(alignment: .topLeading) {
            if !item.isPlayableVideo {
                Text("Unavailable")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.red.opacity(0.84), in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous))
                    .padding(4)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if let duration = item.duration, duration > 0 {
                Text(FormatUtils.duration(duration))
                    .font(.caption2.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous))
                    .padding(4)
            }
        }
    }

    @ViewBuilder
    private func selectionRowMeta(_ item: FavoriteContentResult.FavoriteMedia) -> some View {
        let play = item.cntInfo?.play
        let danmaku = item.cntInfo?.danmaku
        if play != nil || danmaku != nil {
            HStack(spacing: 10) {
                if let play {
                    Label(FormatUtils.viewCount(play), systemImage: "play.rectangle")
                }
                if let danmaku {
                    Label(FormatUtils.viewCount(danmaku), systemImage: "text.bubble")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .labelStyle(.titleAndIcon)
        }
    }

    private func applyNavigationAndSearch<Content: View>(to content: Content) -> some View {
        content
            .appAmbientBrowseBackground()
            .navigationTitle(model.displayTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .searchable(text: $searchText, prompt: Text(String(localized: "Search in folder")))
            .onSubmit(of: .search) { model.search(searchText) }
            .onChange(of: searchText) { _, newValue in
                if model.isSeason {
                    model.search(newValue)
                } else if newValue.isEmpty, model.activeKeyword != nil {
                    model.search(nil)
                }
            }
    }

    private func applyOverlaysAndTasks<Content: View>(to content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) { partitionFilterBar }
            .safeAreaInset(edge: .bottom, spacing: 0) { selectionActionBar }
            .overlay { if visibleItems.isEmpty, !showsInitialPlaceholder { emptyContent } }
            .overlay(alignment: .bottom) {
                if let notice = model.notice { ToastView(message: notice).padding() }
            }
            .task(id: model.notice?.id) {
                let noticeID = model.notice?.id
                guard noticeID != nil else { return }
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled, model.notice?.id == noticeID { model.notice = nil }
            }
            .task { await model.loadInitial() }
    }

    private func applySheetsAndDialogs<Content: View>(to content: Content) -> some View {
        content
            .sheet(item: $destination) { request in
                FavoriteDestinationSheet(model: model, request: request).id(request.id)
            }
            .sheet(isPresented: $showEditFolderSheet) {
                EditFavoriteFolderSheet(model: model)
            }
            .sheet(isPresented: $showSmartBatchSheet) {
                if let accountID = model.accountID, let ownerMid = model.sourceOwnerID {
                    FavoriteSmartBatchSheet(
                        sourceMediaID: model.mediaID,
                        sourceTitle: model.displayTitle,
                        sourceOwnerMid: ownerMid,
                        accountID: accountID,
                        partitions: model.partitions,
                        reportedTotalCount: model.reportedMediaCount
                    ) { outcome in
                        await model.handleSmartBatchMutation(outcome)
                    }
                }
            }
            .confirmationDialog(
                pendingRemoval?.item.title ?? "",
                isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
                titleVisibility: .visible
            ) {
                if let request = pendingRemoval {
                    Button("Remove from Folder", role: .destructive) { model.startAction(request) }
                }
            }
            .confirmationDialog(
                "Clean all invalid videos in this folder?",
                isPresented: $showCleanInvalidConfirm,
                titleVisibility: .visible
            ) {
                Button("Clean Invalid Videos", role: .destructive) {
                    Task { await model.cleanInvalidVideos() }
                }
            }
    }

    private func applyAlertsAndSecondaryDialogs<Content: View>(to content: Content) -> some View {
        content
            .confirmationDialog(
                String(format: String(localized: "%lld selected"), model.selectedCount),
                isPresented: $showBatchRemoveConfirm,
                titleVisibility: .visible
            ) {
                Button("Remove from Folder", role: .destructive) {
                    Task { await model.batchRemoveSelected() }
                }
            }
            .confirmationDialog(
                String(format: String(localized: "Unsubscribe from “%@”?"), model.displayTitle),
                isPresented: $showUnsubscribeConfirm,
                titleVisibility: .visible
            ) {
                Button("Unsubscribe", role: .destructive) {
                    Task {
                        let ok = await model.unsubscribe()
                        guard ok, !Task.isCancelled else { return }
                        try? await Task.sleep(for: .milliseconds(650))
                        guard !Task.isCancelled else { return }
                        dismiss()
                    }
                }
            }
            .alert("Operation Failed", isPresented: actionErrorPresented) {
                Button("OK") { model.clearActionError() }
            } message: {
                Text(model.actionError ?? "")
            }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if model.isSelecting {
                Button(model.allVisibleSelected ? String(localized: "Deselect All") : String(localized: "Select All")) {
                    model.toggleSelectAll()
                }
                .disabled(model.activeActionID != nil || model.selectableItems.isEmpty)

                Button("Done") {
                    model.exitSelectionMode()
                }
                .fontWeight(.semibold)
                .disabled(model.activeActionID != nil)
            } else {
                if !model.isSeason {
                    sortMenuButton
                }

                if model.hasPlayableVideos {
                    playAllButton
                }

                if (model.ownsFolder && !model.isSeason) || model.canUnsubscribe {
                    folderMoreMenu
                }
            }
        }
    }

    private var sortMenuButton: some View {
        Menu {
            ForEach(FavoriteDetailViewModel.SortOrder.allCases) { order in
                Button {
                    model.setSortOrder(order)
                } label: {
                    if model.sortOrder == order {
                        Label(order.label, systemImage: "checkmark")
                    } else {
                        Text(order.label)
                    }
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
        .disabled(model.activeActionID != nil)
        .accessibilityLabel(Text("Sort"))
    }

    private var playAllButton: some View {
        Button {
            playAll()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "play.fill")
                    .font(.caption.weight(.semibold))
                Text("Play All")
                    .font(.subheadline.weight(.medium))
            }
        }
        .disabled(model.activeActionID != nil)
        .accessibilityIdentifier("favoriteDetail.playAll")
    }

    private var folderMoreMenu: some View {
        Menu {
            if model.ownsFolder && !model.isSeason {
                Button {
                    model.enterSelectionMode()
                } label: {
                    Label("Select", systemImage: "checkmark.circle")
                }
                .disabled(model.selectableItems.isEmpty)

                Button {
                    showSmartBatchSheet = true
                } label: {
                    Label("Smart Batch Organize", systemImage: "slider.horizontal.3")
                }

                if model.canEditFolder {
                    Button {
                        showEditFolderSheet = true
                    } label: {
                        Label("Edit Folder", systemImage: "pencil")
                    }
                }

                Divider()

                Button {
                    showCleanInvalidConfirm = true
                } label: {
                    Label("Clean Invalid Videos", systemImage: "sparkles")
                }
            }

            if model.canUnsubscribe {
                Button(role: .destructive) {
                    showUnsubscribeConfirm = true
                } label: {
                    Label("Unsubscribe", systemImage: "star.slash")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .disabled(model.activeActionID != nil)
        .accessibilityLabel(Text("More"))
    }

    @ViewBuilder
    private var partitionFilterBar: some View {
        if !model.isSeason && !model.partitions.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    partitionCapsule(
                        title: String(localized: "All Partitions"),
                        count: nil,
                        isSelected: model.selectedTid == 0
                    ) {
                        UISelectionFeedbackGenerator().selectionChanged()
                        model.selectPartition(0)
                    }

                    ForEach(model.partitions) { partition in
                        partitionCapsule(
                            title: partition.name,
                            count: partition.count,
                            isSelected: model.selectedTid == partition.tid
                        ) {
                            UISelectionFeedbackGenerator().selectionChanged()
                            model.selectPartition(partition.tid)
                        }
                    }
                }
                .padding(.horizontal, AppSpacing.l)
                .padding(.vertical, AppSpacing.s)
            }
            .background(.bar)
            .overlay(alignment: .bottom) {
                Divider()
            }
        }
    }

    private func partitionCapsule(
        title: String,
        count: Int?,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.subheadline.weight(isSelected ? .semibold : .medium))
                    .lineLimit(1)
                if let count {
                    Text(verbatim: "\(count)")
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .opacity(isSelected ? 0.88 : 0.72)
                }
            }
            .foregroundStyle(isSelected ? .white : .primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(isSelected ? AnyShapeStyle(Color.biliAccent) : AnyShapeStyle(AppFill.inset), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(model.activeActionID != nil)
    }

    @ViewBuilder
    private var selectionActionBar: some View {
        if model.isSelecting {
            let hasAnySelected = model.selectedCount > 0
            let hasPlayableSelected = !model.selectedPlayableItems.isEmpty
            let isBusy = model.activeActionID != nil

            VStack(spacing: 10) {
                smartBatchQuickEntryButton(isBusy: isBusy)

                HStack {
                    Button {
                        model.toggleSelectAll()
                    } label: {
                        Text(model.allVisibleSelected ? "Deselect All" : "Select All")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color.biliAccent)
                    }
                    .disabled(isBusy || model.selectableItems.isEmpty)

                    Spacer()

                    if isBusy {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text(String(format: String(localized: "%lld selected"), model.selectedCount))
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 8) {
                    selectionBarButton(
                        title: String(localized: "Move"),
                        systemImage: "folder",
                        tint: .primary,
                        disabled: isBusy || !hasPlayableSelected
                    ) {
                        if let request = model.makeBatchTransferRequest(.move) {
                            destination = .batch(request)
                        }
                    }

                    selectionBarButton(
                        title: String(localized: "Copy"),
                        systemImage: "doc.on.doc",
                        tint: .primary,
                        disabled: isBusy || !hasPlayableSelected
                    ) {
                        if let request = model.makeBatchTransferRequest(.copy) {
                            destination = .batch(request)
                        }
                    }

                    selectionBarButton(
                        title: String(localized: "Watch Later"),
                        systemImage: "clock",
                        tint: .primary,
                        disabled: isBusy || !hasPlayableSelected
                    ) {
                        Task { await model.batchAddToWatchLater() }
                    }

                    selectionBarButton(
                        title: String(localized: "Remove"),
                        systemImage: "trash",
                        tint: .red,
                        disabled: isBusy || !hasAnySelected
                    ) {
                        showBatchRemoveConfirm = true
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background { selectionBarGlassSurface }
            .frame(maxWidth: LibraryRowMetrics.maximumContentWidth)
            .padding(.horizontal, AppSpacing.l)
            .padding(.bottom, AppSpacing.s)
        }
    }

    private var selectionBarGlassSurface: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(.ultraThinMaterial)
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
    }

    private func selectionBarButton(
        title: String,
        systemImage: String,
        tint: Color,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 16, weight: .semibold))
                Text(title)
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(disabled ? Color.secondary.opacity(0.45) : tint)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func smartBatchQuickEntryButton(isBusy: Bool) -> some View {
        Button {
            showSmartBatchSheet = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "slider.horizontal.3")
                    .font(.caption.weight(.semibold))
                Text("Smart Batch Organize")
                    .font(.caption.weight(.semibold))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(Color.biliAccent)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.biliAccent.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
    }

    private var actionErrorPresented: Binding<Bool> {
        Binding(
            get: { destination == nil && !showEditFolderSheet && !showSmartBatchSheet && model.actionError != nil },
            set: { if !$0 { model.clearActionError() } }
        )
    }

    @ViewBuilder
    private var emptyContent: some View {
        if !model.hasLoaded || model.canRetryLoading {
            failureContent
        } else if let keyword = model.activeKeyword {
            ContentUnavailableView.search(text: keyword)
        } else {
            ContentUnavailableView("Empty Folder", systemImage: "folder")
        }
    }

    private var failureContent: some View {
        ContentUnavailableView {
            Label("Load Failed", systemImage: "exclamationmark.triangle")
        } description: {
            if let error = model.loadError { Text(error) }
        } actions: {
            Button("Retry") { Task { await model.retry() } }.buttonStyle(.borderedProminent)
        }
    }

    private func hasItemMenu(_ item: FavoriteContentResult.FavoriteMedia) -> Bool {
        item.isPlayableVideo || (item.isVideo && model.ownsFolder) || (item.upper?.mid ?? 0) > 0
    }

    private func makeItemMenu(
        for item: FavoriteContentResult.FavoriteMedia,
        sourceView: UIView?
    ) -> UIMenu? {
        guard hasItemMenu(item) else { return nil }
        var children: [UIMenuElement] = []

        if item.isPlayableVideo, let url = URL(string: "https://www.bilibili.com/video/av\(item.id)") {
            children.append(UIAction(
                title: String(localized: "Share"),
                image: UIImage(systemName: "square.and.arrow.up")
            ) { [weak sourceView] _ in
                presentShareSheet(url: url, sourceView: sourceView)
            })
            children.append(UIAction(
                title: String(localized: "Copy Link"),
                image: UIImage(systemName: "link")
            ) { _ in
                UIPasteboard.general.url = url
                model.notice = ToastMessage(text: String(localized: "Copied"), style: .success)
            })
            children.append(contentsOf: mutationActions(for: item))
        }

        if let mid = item.upper?.mid, mid > 0 {
            children.append(UIAction(
                title: String(localized: "View Uploader"),
                image: UIImage(systemName: "person.crop.circle")
            ) { _ in
                coordinator.navigate(to: .userSpace(mid))
            })
        }

        if let request = model.actionRequest(.remove, item: item) {
            children.append(UIAction(
                title: String(localized: "Remove from Folder"),
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { _ in
                pendingRemoval = request
            })
        }

        return children.isEmpty ? nil : UIMenu(children: children)
    }

    private func mutationActions(for item: FavoriteContentResult.FavoriteMedia) -> [UIAction] {
        var actions: [UIAction] = []
        if let request = model.actionRequest(.watchLater, item: item) {
            actions.append(UIAction(
                title: String(localized: "Watch Later"),
                image: UIImage(systemName: "clock")
            ) { _ in
                model.startAction(request)
            })
        }
        if let request = model.actionRequest(.save, item: item) {
            actions.append(UIAction(
                title: String(localized: "Add to Favorites"),
                image: UIImage(systemName: "star")
            ) { _ in
                destination = .single(request)
            })
        }
        if let request = model.actionRequest(.copy, item: item) {
            actions.append(UIAction(
                title: String(localized: "Copy to Folder"),
                image: UIImage(systemName: "doc.on.doc")
            ) { _ in
                destination = .single(request)
            })
        }
        if let request = model.actionRequest(.move, item: item) {
            actions.append(UIAction(
                title: String(localized: "Move to Folder"),
                image: UIImage(systemName: "folder")
            ) { _ in
                destination = .single(request)
            })
        }
        return actions
    }

    @MainActor
    private func presentShareSheet(url: URL, sourceView: UIView?) {
        let source = SwiftPiliLinkActivityItemSource(url: url, title: model.displayTitle)
        ActivitySharePresenter.present(items: [source], sourceView: sourceView)
    }

    private func playAll() {
        let entries = model.makePlayAllEntries()
        guard !entries.isEmpty else { return }
        let playlistName: String = if let keyword = model.activeKeyword {
            "\(model.displayTitle) (\(keyword))"
        } else {
            model.displayTitle
        }
        _ = PlaylistQueueLauncher.shared.launch(
            playlistName: playlistName,
            entries: entries,
            coordinator: coordinator
        )
    }
}

private struct FavoriteDestinationSheet: View {
    let model: FavoriteDetailViewModel
    let request: FavoriteDetailViewModel.DestinationRequest
    @State private var folders: [FavoriteFolderResult.FavoriteFolder] = []
    @State private var isLoading = false
    @State private var loaded = false
    @State private var attempted = false
    @State private var error: String?
    @State private var showCreateFolderSheet = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            folderList
                .readableFormWidth(.ambientBrowse)
                .navigationTitle(request.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { sheetToolbar }
                .overlay { overlay }
                .sheet(isPresented: $showCreateFolderSheet) {
                    CreateDestinationFolderSheet { created in
                        if !folders.contains(where: { $0.id == created.id }) {
                            folders.insert(created, at: 0)
                        }
                        select(created.id)
                    }
                }
                .alert("Operation Failed", isPresented: actionErrorPresented) {
                    Button("OK") { model.clearActionError(for: request.id) }
                } message: { Text(model.actionError(for: request.id) ?? "") }
        }
        .accentContentBoundary()
        .appAdaptiveSheet(padSizing: .form)
        .interactiveDismissDisabled(model.activeActionID != nil)
        .task { await loadFolders() }
        .onChange(of: model.isCurrentAccount) { if !model.isCurrentAccount { dismiss() } }
        .onDisappear { model.clearActionError(for: request.id) }
    }

    private var folderList: some View {
        List {
            if loaded && model.admits(request) {
                Section {
                    createNewDestinationRow
                }
            }
            if !folders.isEmpty {
                Section {
                    ForEach(folders) { folder in
                        destinationFolderRow(folder)
                    }
                }
            } else if loaded && model.admits(request) {
                Section {
                    Text("No other folders yet. Create one above.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .listRowBackground(AppFill.card)
                }
            }
        }
    }

    private var createNewDestinationRow: some View {
        Button {
            showCreateFolderSheet = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "folder.badge.plus")
                    .font(.title3)
                    .foregroundStyle(Color.biliAccent)
                    .frame(width: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text("New Destination Folder")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color.biliAccent)
                    Text("Supports setting as private folder")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .disabled(model.activeActionID != nil || !model.admits(request))
        .listRowBackground(AppFill.card)
    }

    private func destinationFolderRow(_ folder: FavoriteFolderResult.FavoriteFolder) -> some View {
        Button { select(folder.id) } label: {
            HStack(spacing: 12) {
                FolderIconView(size: 32)
                HStack(spacing: 6) {
                    Text(folder.title)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if folder.isPrivate {
                        Image(systemName: "lock.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if let count = folder.mediaCount {
                    Text("\(count) items").font(.caption).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .disabled(model.activeActionID != nil || !model.admits(request))
        .listRowBackground(AppFill.card)
    }

    @ToolbarContentBuilder
    private var sheetToolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { dismiss() }.disabled(model.activeActionID != nil)
        }
        ToolbarItem(placement: .primaryAction) {
            if model.activeActionID != nil { ProgressView() }
        }
    }

    private var actionErrorPresented: Binding<Bool> {
        Binding(
            get: { !showCreateFolderSheet && model.actionError(for: request.id) != nil },
            set: { if !$0 { model.clearActionError(for: request.id) } }
        )
    }

    @ViewBuilder
    private var overlay: some View {
        if !model.admits(request) {
            ContentUnavailableView("Action Unavailable", systemImage: "folder.badge.questionmark")
        } else if isLoading || !attempted {
            ProgressView()
        } else if !loaded {
            ContentUnavailableView {
                Label("Load Failed", systemImage: "exclamationmark.triangle")
            } description: {
                if let error { Text(error) }
            } actions: {
                Button("Retry") { Task { await loadFolders() } }.buttonStyle(.borderedProminent)
            }
        }
    }

    private func loadFolders() async {
        guard !Task.isCancelled, !isLoading, !loaded, model.admits(request),
              let mid = Int(request.accountID), mid > 0 else { return }
        isLoading = true
        attempted = true
        error = nil
        defer { isLoading = false }
        do {
            let result = try await UserAPI.getFavorites(mid: mid)
            guard !Task.isCancelled, model.admits(request) else { return }
            folders = (result.list ?? []).filter { $0.id > 0 && $0.id != model.mediaID }
            loaded = true
        } catch {
            guard !Task.isCancelled, model.admits(request), !error.isCancellation else { return }
            self.error = error.localizedDescription
        }
    }

    private func select(_ folderID: Int) {
        guard folders.contains(where: { $0.id == folderID }),
              let action = model.startDestination(request, destinationID: folderID) else { return }
        Task {
            guard await action.value, !Task.isCancelled, model.isCurrentAccount else { return }
            dismiss()
        }
    }
}

private struct CreateDestinationFolderSheet: View {
    let onCreated: @MainActor (FavoriteFolderResult.FavoriteFolder) -> Void
    @State private var title = ""
    @State private var intro = ""
    @State private var isPrivate = false
    @State private var isCreating = false
    @State private var createError: String?
    @Environment(\.dismiss) private var dismiss

    private var canCreate: Bool {
        !isCreating && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Folder Title", text: $title)
                    TextField("Description (optional)", text: $intro, axis: .vertical)
                        .lineLimit(2 ... 5)
                }
                Section {
                    Toggle(isOn: $isPrivate) {
                        Label {
                            Text("Private Folder")
                        } icon: {
                            Image(systemName: isPrivate ? "lock.fill" : "lock.open")
                                .foregroundStyle(isPrivate ? Color.biliAccent : Color.secondary)
                        }
                    }
                }
            }
            .navigationTitle("New Destination Folder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { createToolbar }
            .alert("Operation Failed", isPresented: errorPresented) {
                Button("OK") { createError = nil }
            } message: {
                Text(createError ?? "")
            }
        }
        .accentContentBoundary()
        .appAdaptiveSheet(padSizing: .form)
        .interactiveDismissDisabled(isCreating)
    }

    @ToolbarContentBuilder
    private var createToolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { dismiss() }
                .disabled(isCreating)
        }
        ToolbarItem(placement: .confirmationAction) {
            if isCreating {
                ProgressView()
            } else {
                Button("Create & Use") { createFolder() }
                    .fontWeight(.semibold)
                    .disabled(!canCreate)
            }
        }
    }

    private var errorPresented: Binding<Bool> {
        Binding(
            get: { createError != nil },
            set: { if !$0 { createError = nil } }
        )
    }

    private func createFolder() {
        guard canCreate else { return }
        isCreating = true
        createError = nil
        let targetTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetIntro = intro.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetPrivate = isPrivate
        Task {
            do {
                let created = try await UserAPI.createFavoriteFolderReturningFolder(
                    title: targetTitle,
                    intro: targetIntro,
                    isPrivate: targetPrivate
                )
                isCreating = false
                dismiss()
                onCreated(created)
            } catch {
                isCreating = false
                if !BiliAPIRetryPolicy.isCancellation(error) {
                    createError = error.localizedDescription
                }
            }
        }
    }
}

private struct EditFavoriteFolderSheet: View {
    let model: FavoriteDetailViewModel
    @State private var title: String
    @State private var intro: String
    @State private var isPrivate: Bool
    @State private var isSaving = false
    @Environment(\.dismiss) private var dismiss

    init(model: FavoriteDetailViewModel) {
        self.model = model
        _title = State(initialValue: model.displayTitle)
        _intro = State(initialValue: model.currentFolderIntro)
        _isPrivate = State(initialValue: model.currentFolderIsPrivate)
    }

    private var canSave: Bool {
        !isSaving && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Folder Title", text: $title)
                    TextField("Description (optional)", text: $intro, axis: .vertical)
                        .lineLimit(2...5)
                }
                Section {
                    Toggle("Private Folder", isOn: $isPrivate)
                }
            }
            .navigationTitle("Edit Folder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { editToolbar }
            .alert("Operation Failed", isPresented: errorPresented) {
                Button("OK") { model.clearActionError() }
            } message: {
                Text(model.actionError ?? "")
            }
        }
        .accentContentBoundary()
        .appAdaptiveSheet(padSizing: .form)
        .interactiveDismissDisabled(isSaving)
    }

    @ToolbarContentBuilder
    private var editToolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { dismiss() }
                .disabled(isSaving)
        }
        ToolbarItem(placement: .confirmationAction) {
            if isSaving {
                ProgressView()
            } else {
                Button("Save Changes") { save() }
                    .fontWeight(.semibold)
                    .disabled(!canSave)
            }
        }
    }

    private var errorPresented: Binding<Bool> {
        Binding(
            get: { model.actionError != nil },
            set: { if !$0 { model.clearActionError() } }
        )
    }

    private func save() {
        guard canSave else { return }
        isSaving = true
        Task {
            let ok = await model.editFolder(title: title, intro: intro, isPrivate: isPrivate)
            isSaving = false
            if ok {
                dismiss()
            }
        }
    }
}

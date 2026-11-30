import SwiftUI
import UIKit

struct OfflinePlayerLayout {
    let isSplit: Bool
    let playerSize: CGSize
    let primaryColumnWidth: CGFloat
    let metadataWidth: CGFloat

    init(
        containerSize: CGSize,
        layoutContainerSize: CGSize,
        isRegularWidth: Bool,
        supportsPadSplit: Bool,
        isPortraitContent: Bool,
        isCondensed: Bool,
        videoAspectRatio: CGFloat? = nil,
        topSafeArea: CGFloat = 0
    ) {
        let safeWidth = containerSize.width.isFinite ? max(0, containerSize.width) : 0
        let safeHeight = containerSize.height.isFinite ? max(0, containerSize.height) : 0
        let splitReferenceSize = (layoutContainerSize.width > 0 && layoutContainerSize.height > 0)
            ? layoutContainerSize
            : CGSize(width: safeWidth, height: safeHeight)
        let split = DetailSplitPolicy.usesSplit(
            isRegularWidth: isRegularWidth,
            supportsPadSplit: supportsPadSplit,
            containerSize: splitReferenceSize
        )
        isSplit = split
        if split {
            let panelWidth = floor(DetailStageLayout.panelWidth(containerWidth: safeWidth))
            let columnWidth = floor(max(
                0,
                safeWidth - 2 * DetailStageLayout.outerMargin - DetailStageLayout.columnGap - panelWidth
            ))
            let columnHeight = max(0, safeHeight - 2 * DetailStageLayout.outerMargin)
            primaryColumnWidth = columnWidth
            playerSize = DetailStageLayout.videoBox(
                availableWidth: columnWidth,
                heightCap: columnHeight
            )
            metadataWidth = panelWidth
        } else {
            let height = DetailPlayerGeometry.dynamicInlineVideoHeight(
                containerWidth: safeWidth,
                primaryColumnWidth: nil,
                containerHeight: safeHeight,
                topSafeArea: topSafeArea,
                videoAspectRatio: videoAspectRatio,
                isPortraitFallback: isPortraitContent,
                isManuallyCondensed: isCondensed,
                isManualLockActive: isCondensed
            )
            primaryColumnWidth = safeWidth
            playerSize = CGSize(width: safeWidth, height: height)
            metadataWidth = safeWidth
        }
    }
}

struct OfflinePlayerMetadataView: View {
    let title: String
    let ownerName: String
    let qualityLabel: String
    let fileSizeBytes: Int64
    var isBangumi = false
    var isSplit = false
    var onOpenOriginal: (() -> Void)? = nil
    var playlistQueue: PlaybackQueueContext? = nil
    var isPlaying = false
    var orderOption: OfflinePlaylistOrderOption = .sequential
    var onSelectOrderOption: ((OfflinePlaylistOrderOption) -> Void)? = nil
    var onSelectQueueItem: ((String) -> Void)? = nil
    var onMoveQueueItems: ((IndexSet, Int) -> Void)? = nil
    var onRemoveQueueItem: ((String) -> Void)? = nil

    private var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: isSplit ? AppSpacing.m : 12) {
            headerSection

            if isSplit {
                Divider()
                    .opacity(0.24)
            }

            metadataBadges

            if let onOpenOriginal {
                Button(action: onOpenOriginal) {
                    Label(
                        isBangumi
                            ? LocalizedStringKey("View Original Bangumi")
                            : LocalizedStringKey("View Original Video"),
                        systemImage: "arrow.up.forward.app"
                    )
                    .font(.footnote.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(Color.primary)
                .padding(.top, AppSpacing.xs)
                .accessibilityIdentifier("offlinePlayer.openOriginal")
            }

            if let playlistQueue, !playlistQueue.isEmpty {
                OfflinePlaylistWorkbenchView(
                    queue: playlistQueue,
                    isPlaying: isPlaying,
                    isSplit: isSplit,
                    orderOption: orderOption,
                    onSelectOrderOption: { onSelectOrderOption?($0) },
                    onSelectItem: { onSelectQueueItem?($0) },
                    onMoveItems: { onMoveQueueItems?($0, $1) },
                    onRemoveItem: { onRemoveQueueItem?($0) }
                )
                .padding(.top, AppSpacing.s)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, isSplit ? 20 : AppSpacing.l)
        .padding(.vertical, isSplit ? 20 : AppSpacing.l)
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            Text(title)
                .appFont(.screenTitle)
                .fontWeight(.bold)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            if !ownerName.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: isBangumi ? "film.stack" : "person.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(ownerName)
                        .appFont(.screenOwner)
                        .fontWeight(.medium)
                        .foregroundStyle(.primary.opacity(0.88))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
    }

    private var metadataBadges: some View {
        FlowLayout(spacing: AppSpacing.s) {
            Label("Offline", systemImage: "arrow.down.circle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.biliAccent)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.biliAccent.opacity(0.16), in: Capsule())
                .overlay(badgeStroke(Color.biliAccent.opacity(0.28)))

            if !qualityLabel.isEmpty {
                Text(qualityLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary.opacity(0.9))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.10), in: Capsule())
                    .overlay(badgeStroke(Color.white.opacity(0.12)))
            }

            if fileSizeBytes > 0 {
                Label(formattedSize, systemImage: "internaldrive")
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.07), in: Capsule())
                    .overlay(badgeStroke(Color.white.opacity(0.09)))
            }
        }
    }

    private func badgeStroke(_ color: Color) -> some View {
        Capsule()
            .strokeBorder(color, lineWidth: AppStroke.hairlineWidth)
    }
}

struct OfflinePlaylistWorkbenchView: View {
    let queue: PlaybackQueueContext
    let isPlaying: Bool
    let isSplit: Bool
    let orderOption: OfflinePlaylistOrderOption
    let onSelectOrderOption: (OfflinePlaylistOrderOption) -> Void
    let onSelectItem: (String) -> Void
    let onMoveItems: (IndexSet, Int) -> Void
    let onRemoveItem: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isEditing = false

    private var subtitleQueueName: String? {
        guard let raw = queue.offlineQueueName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              raw != String(localized: "Offline Playlist") else {
            return nil
        }
        return raw
    }

    private var canEditQueue: Bool {
        queue.isMutableQueue && queue.totalCount > 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            workbenchHeader
            orderCapsuleStrip

            if isEditing && canEditQueue {
                Text("Drag to reorder or remove items from this queue without deleting files.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
            }

            if queue.totalCount > 1 {
                Divider()
                    .opacity(0.24)
                queueItemsList
            }
        }
        .padding(.vertical, 12)
        .background(workbenchCardBackground)
        .onChange(of: canEditQueue) { _, editable in
            if !editable && isEditing {
                isEditing = false
            }
        }
    }

    private var workbenchHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "list.bullet.rectangle")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.biliAccent)
                        .accessibilityHidden(true)
                    Text(
                        String(
                            format: String(localized: "Offline Playlist (%d / %d)"),
                            queue.displayIndex,
                            queue.totalCount
                        )
                    )
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                }

                if let subtitleQueueName {
                    Text(verbatim: subtitleQueueName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if canEditQueue {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.snappy(duration: 0.22)) {
                        isEditing.toggle()
                    }
                } label: {
                    reorderToggleLabel
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("offlinePlaylist.toggleEdit")
            }
        }
        .padding(.horizontal, 12)
    }

    private var reorderToggleLabel: some View {
        Label(
            isEditing
                ? LocalizedStringKey("Done Reordering")
                : LocalizedStringKey("Reorder"),
            systemImage: isEditing ? "checkmark" : "arrow.up.arrow.down"
        )
        .font(.caption.weight(.semibold))
        .foregroundStyle(isEditing ? Color.biliAccent : .primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            isEditing ? Color.biliAccent.opacity(0.16) : AppFill.inset,
            in: Capsule()
        )
    }

    private var orderCapsuleStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(OfflinePlaylistOrderOption.allCases) { option in
                    let isSelected = option == orderOption
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onSelectOrderOption(option)
                    } label: {
                        orderOptionPill(option: option, isSelected: isSelected)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("offlinePlaylist.order.\(option.rawValue)")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 12)
        }
    }

    private func orderOptionPill(
        option: OfflinePlaylistOrderOption,
        isSelected: Bool
    ) -> some View {
        HStack(spacing: 5) {
            Image(systemName: option.systemImage)
                .font(.caption2.weight(.semibold))
            Text(verbatim: option.label)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(isSelected ? Color.biliAccent : .primary.opacity(0.86))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(orderPillBackground(isSelected: isSelected))
    }

    private func orderPillBackground(isSelected: Bool) -> some View {
        Capsule()
            .fill(isSelected ? Color.biliAccent.opacity(0.16) : AppFill.inset)
            .overlay {
                Capsule()
                    .strokeBorder(
                        AppStroke.chipBorder(
                            isSelected: isSelected,
                            tint: Color.biliAccent,
                            colorScheme: colorScheme
                        ),
                        lineWidth: AppStroke.hairlineWidth
                    )
            }
    }

    private var queueItemsList: some View {
        let indexByID = Dictionary(
            uniqueKeysWithValues: queue.items.enumerated().map { ($0.element.id, $0.offset) }
        )
        let activeID = queue.currentItem?.id
        let maxVisibleRows = isSplit ? 8 : 6
        let rowHeight: CGFloat = 66
        let listHeight = CGFloat(min(queue.items.count, maxVisibleRows)) * rowHeight

        return ScrollViewReader { proxy in
            List {
                ForEach(queue.items) { item in
                    let rowIndex = indexByID[item.id] ?? 0
                    let isActive = item.id == activeID
                    queueRow(item: item, index: rowIndex, isActive: isActive)
                        .id(item.id)
                        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                        .listRowBackground(isActive ? Color.biliAccent.opacity(0.10) : Color.clear)
                        .deleteDisabled(queue.totalCount <= 1)
                        .moveDisabled(queue.totalCount <= 1)
                }
                .onMove { source, destination in
                    onMoveItems(source, destination)
                }
                .onDelete { offsets in
                    let ids = offsets.compactMap { index in
                        queue.items.indices.contains(index) ? queue.items[index].id : nil
                    }
                    for id in ids {
                        onRemoveItem(id)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDisabled(queue.items.count <= maxVisibleRows)
            .frame(height: listHeight)
            .environment(\.editMode, .constant(isEditing ? .active : .inactive))
            .onAppear {
                if let activeID {
                    proxy.scrollTo(activeID, anchor: .center)
                }
            }
            .onChange(of: activeID) { _, newID in
                guard let newID, !isEditing else { return }
                withAnimation(.snappy(duration: 0.22)) {
                    proxy.scrollTo(newID, anchor: .center)
                }
            }
        }
    }

    private func queueRow(
        item: PlaybackQueueItem,
        index: Int,
        isActive: Bool
    ) -> some View {
        Button {
            guard !isEditing else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onSelectItem(item.id)
        } label: {
            HStack(spacing: 10) {
                rowLeadingIndex(index: index, isActive: isActive)
                rowThumbnail(item: item)
                rowMetaColumn(item: item, isActive: isActive)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private func rowLeadingIndex(index: Int, isActive: Bool) -> some View {
        Group {
            if isActive {
                Image(systemName: "waveform")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.biliAccent)
                    .symbolEffect(.variableColor.iterative, isActive: isPlaying)
            } else {
                Text("\(index + 1)")
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 22, alignment: .center)
        .accessibilityHidden(true)
    }

    private func rowThumbnail(item: PlaybackQueueItem) -> some View {
        ZStack(alignment: .bottomTrailing) {
            if let coverURL = item.coverURL, !coverURL.isEmpty {
                CoverImage(
                    urlString: coverURL,
                    displaySize: CGSize(width: 80, height: 46),
                    contentMode: .fill
                )
                .frame(width: 80, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.thumbnail, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: AppRadius.thumbnail, style: .continuous)
                    .fill(AppFill.inset)
                    .frame(width: 80, height: 46)
                    .overlay {
                        Image(systemName: "play.rectangle")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
            }

            if let duration = item.duration, duration > 0 {
                Text(FormatUtils.duration(Int(duration)))
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 4))
                    .padding(3)
            }
        }
        .frame(width: 80, height: 46)
    }

    private func rowMetaColumn(item: PlaybackQueueItem, isActive: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.title)
                .font(.footnote.weight(isActive ? .semibold : .medium))
                .foregroundStyle(isActive ? Color.biliAccent : .primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            HStack(spacing: 6) {
                if let partBadge = item.partBadge {
                    Text(partBadge)
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(isActive ? Color.biliAccent : .secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            isActive ? Color.biliAccent.opacity(0.15) : AppFill.inset,
                            in: Capsule()
                        )
                }
                if !item.artist.isEmpty {
                    Text(item.artist)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var workbenchCardBackground: some View {
        RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
            .fill(AppFill.card.opacity(isSplit ? 0.6 : 0.85))
            .overlay {
                RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                    .strokeBorder(
                        AppStroke.cardBorder(for: colorScheme),
                        lineWidth: AppStroke.hairlineWidth
                    )
            }
    }
}

struct OfflinePlayerPage<Player: View, Metadata: View>: View {
    let layout: OfflinePlayerLayout
    let viewportHeight: CGFloat
    private let player: () -> Player
    private let metadata: () -> Metadata

    init(
        layout: OfflinePlayerLayout,
        viewportHeight: CGFloat,
        @ViewBuilder player: @escaping () -> Player,
        @ViewBuilder metadata: @escaping () -> Metadata
    ) {
        self.layout = layout
        self.viewportHeight = viewportHeight
        self.player = player
        self.metadata = metadata
    }

    var body: some View {
        let stageInset = layout.isSplit ? DetailStageLayout.outerMargin : 0
        let columnHeight = max(0, viewportHeight - 2 * stageInset)
        let columns = layout.isSplit
            ? AnyLayout(HStackLayout(alignment: .top, spacing: DetailStageLayout.columnGap))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
        let panelShape = RoundedRectangle(
            cornerRadius: layout.isSplit ? DetailStageLayout.panelCornerRadius : 0,
            style: .continuous
        )

        columns {
            player()
                .frame(
                    width: layout.playerSize.width,
                    height: layout.playerSize.height,
                    alignment: .topLeading
                )
                .frame(
                    width: layout.primaryColumnWidth,
                    height: layout.isSplit ? columnHeight : layout.playerSize.height,
                    alignment: .top
                )

            ScrollView(.vertical) {
                metadata()
                    .frame(width: layout.metadataWidth, alignment: .topLeading)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .frame(
                width: layout.metadataWidth,
                height: layout.isSplit ? columnHeight : nil,
                alignment: .topLeading
            )
            .frame(maxHeight: layout.isSplit ? nil : .infinity, alignment: .topLeading)
            .clipShape(panelShape)
            .background {
                if layout.isSplit {
                    Color.clear
                        .appCardSurface(in: panelShape)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(stageInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

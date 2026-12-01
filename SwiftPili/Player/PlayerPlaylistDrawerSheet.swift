import SwiftUI
import UIKit

// MARK: - Floating Playlist Capsule (VideoDetail Bottom Overlay)

struct VideoDetailFloatingPlaylistCapsule: View {
    let queue: PlaybackQueueContext
    let isPlaying: Bool
    let onTap: () -> Void

    private var playlistName: String {
        queue.playlistName ?? String(localized: "Playlist")
    }

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onTap()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isPlaying ? "waveform" : "list.bullet")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.biliAccent)
                    .symbolEffect(.variableColor.iterative, isActive: isPlaying)
                    .accessibilityHidden(true)

                Text(playlistName)
                    .appFont(.controlLabel)
                    .fontWeight(.medium)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                if queue.playlistOrderMode != .sequential {
                    Image(systemName: queue.playlistOrderMode.systemImage)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }

                Text("\(queue.displayIndex)/\(queue.totalCount)")
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)

                Image(systemName: "chevron.up")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .appGlass(in: Capsule(), interactive: true)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("videoDetail.playlistCapsule")
        .accessibilityLabel(
            Text(String(format: String(localized: "Playing: %@"), playlistName))
        )
        .accessibilityValue(Text("\(queue.displayIndex)/\(queue.totalCount)"))
        .accessibilityHint(Text("Open playlist"))
    }
}

// MARK: - Half-Screen Playlist Drawer Sheet

struct PlayerPlaylistDrawerSheet: View {
    enum Surface {
        case sheet
        case overlay
    }

    let player: PlayerViewModel
    var surface: Surface = .sheet
    var onClose: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var editMode: EditMode = .inactive

    private var queue: PlaybackQueueContext? {
        player.activeDrawerQueue ?? player.activePlaylistQueue
    }

    private var navigationTitleText: String {
        if let queue {
            return "\(queue.drawerTitle) (\(queue.displayIndex)/\(queue.totalCount))"
        }
        return String(localized: "Episodes")
    }

    var body: some View {
        Group {
            switch surface {
            case .sheet:
                sheetBody
            case .overlay:
                overlayBody
            }
        }
        .onChange(of: queue == nil) { _, isGone in
            if isGone {
                closeDrawer()
            }
        }
        .onChange(of: queue?.isMutableQueue ?? false) { _, isMutable in
            if !isMutable, editMode == .active {
                editMode = .inactive
            }
        }
    }

    private var sheetBody: some View {
        NavigationStack {
            drawerMainContent
                .navigationTitle(navigationTitleText)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if queue?.isPlaylist == true {
                            exitPlaylistButton
                        }
                    }

                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if let queue, queue.isMutableQueue {
                            mutableQueueOrderMenu(queue: queue)
                        }

                        Button("Done") {
                            handleDoneTap()
                        }
                    }
                }
        }
        .appAdaptiveSheet(
            compactDetents: [.medium, .large],
            padSizing: .form,
            interactiveUpThrough: .medium
        )
        .accentContentBoundary()
    }

    private var overlayBody: some View {
        let shape = RoundedRectangle(cornerRadius: AppRadius.panel, style: .continuous)
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(navigationTitleText)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if let queue, queue.isMutableQueue {
                    mutableQueueOrderMenu(queue: queue)
                }
                if queue?.isPlaylist == true {
                    exitPlaylistButton
                        .font(.caption.weight(.semibold))
                }
                Button("Done") {
                    handleDoneTap()
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.biliAccent)
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider().overlay(.white.opacity(0.12))

            drawerMainContent
                .scrollContentBackground(.hidden)
        }
        .frame(width: 348)
        .clipShape(shape)
        .appGlass(in: shape)
        .environment(\.colorScheme, .dark)
        .accentContentBoundary()
    }

    @ViewBuilder
    private var drawerMainContent: some View {
        if let queue {
            playlistContent(queue: queue)
        } else {
            ContentUnavailableView(
                "Playlist Ended",
                systemImage: "list.bullet.rectangle"
            )
        }
    }

    private var exitPlaylistButton: some View {
        Button("Exit Playlist", role: .destructive) {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            player.exitPlaylistMode()
            closeDrawer()
        }
        .accessibilityIdentifier("playlistDrawer.exit")
    }

    private func handleDoneTap() {
        if editMode == .active {
            withAnimation(.snappy(duration: 0.22)) {
                editMode = .inactive
            }
        } else {
            closeDrawer()
        }
    }

    private func closeDrawer() {
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }

    private func mutableQueueOrderMenu(queue: PlaybackQueueContext) -> some View {
        Menu {
            Picker(
                "Playback Order",
                selection: Binding(
                    get: { queue.playlistOrderMode },
                    set: { mode in
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        player.setPlaylistOrderMode(mode)
                    }
                )
            ) {
                ForEach(PlaylistOrderMode.allCases) { mode in
                    Label(mode.label, systemImage: mode.systemImage)
                        .tag(mode)
                        .accessibilityIdentifier("playlistDrawer.mode.\(mode.rawValue)")
                }
            }
            .pickerStyle(.inline)

            Divider()

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.snappy(duration: 0.22)) {
                    editMode = editMode == .active ? .inactive : .active
                }
            } label: {
                Label(
                    editMode == .active
                        ? String(localized: "Done Reordering")
                        : String(localized: "Reorder"),
                    systemImage: "arrow.up.arrow.down"
                )
            }
            .accessibilityIdentifier("playlistDrawer.reorder")
        } label: {
            Image(systemName: queue.playlistOrderMode.systemImage)
        }
        .accessibilityLabel(Text("Playback Order"))
        .accessibilityValue(Text(queue.playlistOrderMode.label))
    }

    private func playlistContent(queue: PlaybackQueueContext) -> some View {
        let indexByID = Dictionary(
            uniqueKeysWithValues: queue.items.enumerated().map { ($0.element.id, $0.offset) }
        )
        let activeID = queue.currentItem?.id

        return ScrollViewReader { proxy in
            List {
                if queue.isMutableQueue {
                    ForEach(queue.items) { item in
                        drawerListRow(
                            item: item,
                            queueKind: queue.kind,
                            index: indexByID[item.id] ?? 0,
                            isActive: item.id == activeID
                        )
                    }
                    .onMove { source, destination in
                        player.movePlaylistItems(fromOffsets: source, toOffset: destination)
                    }
                    .onDelete { offsets in
                        let idsToRemove = offsets.compactMap { index in
                            queue.items.indices.contains(index) ? queue.items[index].id : nil
                        }
                        for id in idsToRemove {
                            player.removePlaylistItem(id: id)
                        }
                    }
                } else {
                    ForEach(queue.items) { item in
                        drawerListRow(
                            item: item,
                            queueKind: queue.kind,
                            index: indexByID[item.id] ?? 0,
                            isActive: item.id == activeID
                        )
                    }
                }
            }
            .listStyle(.plain)
            .environment(\.editMode, queue.isMutableQueue ? $editMode : .constant(.inactive))
            .onAppear {
                if let activeID {
                    proxy.scrollTo(activeID, anchor: .center)
                }
            }
        }
    }

    private func drawerListRow(
        item: PlaybackQueueItem,
        queueKind: PlaybackQueueContext.Kind,
        index: Int,
        isActive: Bool
    ) -> some View {
        playlistRow(
            item: item,
            queueKind: queueKind,
            index: index,
            isActive: isActive
        )
        .id(item.id)
        .listRowInsets(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14))
        .listRowBackground(
            isActive ? Color.biliAccent.opacity(0.10) : nil
        )
    }

    private func playlistRow(
        item: PlaybackQueueItem,
        queueKind: PlaybackQueueContext.Kind,
        index: Int,
        isActive: Bool
    ) -> some View {
        let primaryTitle: String
        let secondarySubtitle: String
        let showsPartTitleInline: Bool
        switch queueKind {
        case .bangumiSeason:
            primaryTitle = item.artist.isEmpty ? item.title : item.artist
            secondarySubtitle = item.artist.isEmpty ? "" : item.title
            showsPartTitleInline = true
        case .videoParts:
            if let partTitle = item.partTitle, !partTitle.isEmpty {
                primaryTitle = partTitle
                secondarySubtitle = item.title
                showsPartTitleInline = false
            } else {
                primaryTitle = item.title
                secondarySubtitle = item.artist
                showsPartTitleInline = true
            }
        case .ugcSeason, .playlist, .offline:
            primaryTitle = item.title
            secondarySubtitle = item.artist
            showsPartTitleInline = true
        }

        return Button {
            guard editMode != .active else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            _ = player.jumpToDrawerQueueItem(id: item.id)
            dismiss()
        } label: {
            HStack(spacing: 10) {
                rowLeadingIndex(index: index, isActive: isActive)
                rowThumbnail(item: item)

                VStack(alignment: .leading, spacing: 4) {
                    Text(primaryTitle)
                        .font(.subheadline.weight(isActive ? .semibold : .medium))
                        .foregroundStyle(isActive ? Color.biliAccent : .primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    if let partBadge = item.partBadge {
                        HStack(spacing: 5) {
                            Text(partBadge)
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(isActive ? Color.biliAccent : .secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(
                                    isActive
                                        ? Color.biliAccent.opacity(0.15)
                                        : AppFill.inset,
                                    in: Capsule()
                                )
                            if showsPartTitleInline, let partTitle = item.partTitle, !partTitle.isEmpty {
                                Text(partTitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }

                    if !secondarySubtitle.isEmpty {
                        Text(secondarySubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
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
                    .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
            } else {
                Text("\(index + 1)")
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 24, alignment: .center)
        .accessibilityHidden(true)
    }

    private func rowThumbnail(item: PlaybackQueueItem) -> some View {
        ZStack(alignment: .bottomTrailing) {
            if let coverURL = item.coverURL, !coverURL.isEmpty {
                CoverImage(
                    urlString: coverURL,
                    displaySize: CGSize(width: 88, height: 50),
                    contentMode: .fill
                )
                .frame(width: 88, height: 50)
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.thumbnail, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: AppRadius.thumbnail, style: .continuous)
                    .fill(AppFill.inset)
                    .frame(width: 88, height: 50)
                    .overlay {
                        Image(systemName: "play.fill")
                            .font(.subheadline)
                            .foregroundStyle(.tertiary)
                    }
            }

            if let duration = item.duration, duration > 0 {
                Text(FormatUtils.duration(Int(duration)))
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1.5)
                    .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 4))
                    .padding(4)
            }
        }
        .frame(width: 88, height: 50)
    }
}

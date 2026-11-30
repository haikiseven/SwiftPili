import SwiftUI

extension DownloadsView {
    // MARK: - Completed Single Video Row

    @ViewBuilder
    func completedRow(
        _ item: DownloadedVideo,
        in shown: [DownloadedVideo],
        columnWidth: CGFloat?
    ) -> some View {
        if isSelectionMode {
            let isSelected = batchSelection.contains(item.id)
            Button {
                batchSelection.toggle(item.id)
            } label: {
                completedRowCard(
                    item,
                    columnWidth: columnWidth,
                    isSelectionMode: true,
                    isSelected: isSelected
                )
            }
            .buttonStyle(.plain)
        } else {
            ZoomSourceButton(
                id: item.id,
                cornerRadius: AppRadius.card,
                open: { zoom in open(item, in: shown, zoom: zoom) },
                label: {
                    completedRowCard(
                        item,
                        columnWidth: columnWidth,
                        isSelectionMode: false,
                        isSelected: false
                    )
                }
            )
            .overlay(alignment: .topTrailing) {
                rowMenuButton {
                    completedActions(item, in: shown)
                }
            }
            .contentShape(
                .contextMenuPreview,
                RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
            )
            .contextMenu {
                completedActions(item, in: shown)
            }
        }
    }

    private func completedRowCard(
        _ item: DownloadedVideo,
        columnWidth: CGFloat?,
        isSelectionMode: Bool,
        isSelected: Bool
    ) -> some View {
        let width = coverWidth(columnWidth: columnWidth)
        let height = coverHeight(for: width)
        let shape = RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
        return HStack(alignment: .center, spacing: RowGeometry.coverToTextSpacing) {
            if isSelectionMode {
                selectionCheckbox(isSelected: isSelected)
            }

            HStack(alignment: .top, spacing: RowGeometry.coverToTextSpacing) {
                downloadRowCover(
                    coverURL: item.coverURL,
                    width: width,
                    height: height,
                    durationSeconds: item.durationSeconds,
                    watchedFraction: item.watchedFraction
                )

                VStack(alignment: .leading, spacing: 5) {
                    Text(item.title)
                        .appFont(.libraryRowTitle)
                        .fontWeight(.medium)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .padding(.trailing, isSelectionMode ? 0 : Self.trailingMenuTitleInset)

                    Spacer(minLength: 2)

                    if !item.ownerName.isEmpty {
                        Text(item.ownerName)
                            .appFont(.libraryRowMeta)
                            .lineLimit(1)
                            .foregroundStyle(.secondary)
                    }

                    completedMetadataFooter(item)
                }
                .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
            }
        }
        .padding(AppSpacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .appCardSurface(in: shape)
        .overlay {
            if isSelectionMode, isSelected {
                shape.strokeBorder(Color.biliAccent, lineWidth: 1.5)
            }
        }
        .videoCardSurface()
    }

    private func completedMetadataFooter(_ item: DownloadedVideo) -> some View {
        let isBroken = brokenIDs.contains(item.id)
        let primaryMeta = HStack(spacing: 6) {
            qualityBadge(item.qualityLabel)
                .fixedSize()
            Text(byteString(item.fileSizeBytes))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        let missingTag = HStack(spacing: 3) {
            Image(systemName: "exclamationmark.triangle.fill")
                .accessibilityHidden(true)
            Text("Missing files")
        }
        .foregroundStyle(.red)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)

        return Group {
            if isBroken {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        primaryMeta
                        missingTag
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        primaryMeta
                        missingTag
                    }
                }
            } else {
                primaryMeta
            }
        }
        .appFont(.libraryRowMeta)
        .foregroundStyle(.secondary)
    }

    // MARK: - Uploader Group Card (Mode 2: By Uploader)

    func uploaderGroupRow(_ group: DownloadUploaderGroup) -> some View {
        let isExpanded = expandedUploaderIDs.contains(group.id)
        let groupIDs = group.videos.map(\.id)
        let allSelected = batchSelection.allSelected(in: groupIDs)
        let shape = RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)

        return VStack(alignment: .leading, spacing: 0) {
            uploaderGroupHeader(
                group,
                isExpanded: isExpanded,
                allSelected: allSelected,
                groupIDs: groupIDs
            )

            if isExpanded {
                Divider()
                    .padding(.horizontal, AppSpacing.m)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(group.videos.enumerated()), id: \.element.id) { index, video in
                        if index > 0 {
                            Divider()
                                .padding(.leading, AppSpacing.m)
                        }
                        uploaderVideoRow(video, in: group)
                    }
                }
                .padding(.vertical, AppSpacing.xs)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .appCardSurface(in: shape)
        .overlay {
            if isSelectionMode, allSelected {
                shape.strokeBorder(Color.biliAccent, lineWidth: 1.5)
            }
        }
        .contentShape(.contextMenuPreview, shape)
        .contextMenu {
            if !isSelectionMode {
                uploaderGroupActions(group, isExpanded: isExpanded)
            }
        }
    }

    private func uploaderGroupHeader(
        _ group: DownloadUploaderGroup,
        isExpanded: Bool,
        allSelected: Bool,
        groupIDs: [String]
    ) -> some View {
        let playable = group.videos.filter { !brokenIDs.contains($0.id) }
        let countText = String(format: String(localized: "%lld videos"), group.videos.count)
        let sizeText = byteString(group.totalBytes)

        return VStack(alignment: .leading, spacing: AppSpacing.s) {
            HStack(alignment: .center, spacing: AppSpacing.s + 2) {
                if isSelectionMode {
                    Button {
                        batchSelection.toggleGroup(groupIDs)
                    } label: {
                        selectionCheckbox(isSelected: allSelected)
                    }
                    .buttonStyle(.plain)
                }

                uploaderAvatarButton(group)

                Button {
                    toggleUploaderExpanded(group.id)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(group.ownerName)
                            .appFont(.libraryRowTitle)
                            .fontWeight(.semibold)
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        HStack(spacing: 6) {
                            Text(verbatim: "\(countText) / \(sizeText)")
                                .monospacedDigit()
                                .lineLimit(1)
                            if group.brokenCount > 0 {
                                HStack(spacing: 2) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .accessibilityHidden(true)
                                    Text(verbatim: "\(group.brokenCount)")
                                        .monospacedDigit()
                                }
                                .foregroundStyle(.red)
                            }
                        }
                        .appFont(.libraryRowMeta)
                        .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if !isSelectionMode {
                    Menu {
                        uploaderGroupActions(group, isExpanded: isExpanded)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Download actions"))
                }
            }

            uploaderGroupActionRow(
                group: group,
                playable: playable,
                isExpanded: isExpanded
            )
        }
        .padding(AppSpacing.m)
    }

    @ViewBuilder
    private func uploaderAvatarButton(_ group: DownloadUploaderGroup) -> some View {
        let avatar = UploaderAvatarView(
            urlString: group.ownerAvatarURL,
            name: group.ownerName,
            size: 42
        )
        if !isSelectionMode, let mid = group.ownerMid, mid > 0 {
            Button {
                coordinator.navigate(to: .userSpace(mid))
            } label: {
                avatar
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("View Personal Space"))
        } else {
            avatar
        }
    }

    private func uploaderGroupActionRow(
        group: DownloadUploaderGroup,
        playable: [DownloadedVideo],
        isExpanded: Bool
    ) -> some View {
        HStack(spacing: AppSpacing.s) {
            if !isSelectionMode, let first = playable.first {
                Button {
                    open(first, in: playable, queueTitle: group.ownerName)
                } label: {
                    Label("Play Queue", systemImage: "play.fill")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .buttonBorderShape(.capsule)
                .tint(.biliAccent)
            }

            if !isSelectionMode, let mid = group.ownerMid, mid > 0 {
                Button {
                    coordinator.navigate(to: .userSpace(mid))
                } label: {
                    Label("View Personal Space", systemImage: "person.crop.circle")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .buttonBorderShape(.capsule)
                .tint(.secondary)
            }

            Spacer(minLength: 0)

            Button {
                toggleUploaderExpanded(group.id)
            } label: {
                HStack(spacing: 4) {
                    Text(isExpanded ? LocalizedStringKey("Collapse") : LocalizedStringKey("Expand"))
                        .font(.caption.weight(.medium))
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                .foregroundStyle(.secondary)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func uploaderVideoRow(
        _ video: DownloadedVideo,
        in group: DownloadUploaderGroup
    ) -> some View {
        let isBroken = brokenIDs.contains(video.id)
        let isSelected = batchSelection.contains(video.id)

        return HStack(alignment: .center, spacing: AppSpacing.s) {
            Button {
                if isSelectionMode {
                    batchSelection.toggle(video.id)
                } else {
                    open(video, in: group.videos, queueTitle: group.ownerName)
                }
            } label: {
                HStack(alignment: .top, spacing: AppSpacing.s) {
                    if isSelectionMode {
                        selectionCheckbox(isSelected: isSelected)
                            .padding(.top, 12)
                    }

                    downloadRowCover(
                        coverURL: video.coverURL,
                        width: 96,
                        height: 54,
                        durationSeconds: video.durationSeconds,
                        watchedFraction: video.watchedFraction
                    )

                    VStack(alignment: .leading, spacing: 4) {
                        Text(video.title)
                            .appFont(.libraryRowMeta)
                            .fontWeight(.medium)
                            .foregroundStyle(isBroken ? .secondary : .primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        HStack(spacing: 6) {
                            qualityBadge(video.qualityLabel)
                                .fixedSize()
                            Text(byteString(video.fileSizeBytes))
                                .monospacedDigit()
                                .lineLimit(1)
                            if isBroken {
                                Text("Missing files")
                                    .foregroundStyle(.red)
                                    .lineLimit(1)
                            }
                        }
                        .appFont(.libraryRowFooter)
                        .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, AppSpacing.s)
                .padding(.leading, AppSpacing.m)
                .padding(.trailing, isSelectionMode ? AppSpacing.m : 0)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !isSelectionMode {
                Menu {
                    completedActions(video, in: group.videos)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, AppSpacing.xs)
                .accessibilityLabel(Text("Download actions"))
            }
        }
        .contextMenu {
            if !isSelectionMode {
                completedActions(video, in: group.videos)
            }
        }
    }

    @ViewBuilder
    private func uploaderGroupActions(_ group: DownloadUploaderGroup, isExpanded: Bool) -> some View {
        let playable = group.videos.filter { !brokenIDs.contains($0.id) }
        if let first = playable.first {
            Button {
                open(first, in: playable, queueTitle: group.ownerName)
            } label: {
                Label("Play Queue", systemImage: "play.fill")
            }
        }
        if let mid = group.ownerMid, mid > 0 {
            Button {
                coordinator.navigate(to: .userSpace(mid))
            } label: {
                Label("View Personal Space", systemImage: "person.crop.circle")
            }
        }
        Button {
            toggleUploaderExpanded(group.id)
        } label: {
            Label(
                isExpanded ? LocalizedStringKey("Collapse") : LocalizedStringKey("Expand"),
                systemImage: isExpanded ? "chevron.up" : "chevron.down"
            )
        }
        Button(role: .destructive) {
            pendingUploaderDelete = group
        } label: {
            Label("Delete All", systemImage: "trash")
        }
    }

    private func toggleUploaderExpanded(_ id: String) {
        withAnimation(.easeInOut(duration: 0.2)) {
            if expandedUploaderIDs.contains(id) {
                expandedUploaderIDs.remove(id)
            } else {
                expandedUploaderIDs.insert(id)
            }
        }
    }

    // MARK: - Bangumi Archive Entry Card (Footer in By Uploader Mode)

    func bangumiArchiveFooterCard(_ bangumiItems: [DownloadedVideo]) -> some View {
        let totalBytes = bangumiItems.reduce(Int64(0)) { $0 + max(0, $1.fileSizeBytes) }
        let countText = String(format: String(localized: "%d episodes"), bangumiItems.count)
        let sizeText = byteString(totalBytes)
        let shape = RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)

        return Button {
            switchBrowseMode(to: .series)
        } label: {
            HStack(spacing: AppSpacing.m) {
                Image(systemName: "tv.and.mediabox")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color.biliAccent)
                    .frame(width: 40, height: 40)
                    .background(Color.biliAccent.opacity(0.12), in: Circle())
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Bangumi & Shows")
                        .appFont(.libraryRowTitle)
                        .fontWeight(.semibold)
                        .foregroundStyle(.primary)

                    Text(verbatim: "\(countText) / \(sizeText)")
                        .appFont(.libraryRowMeta, monospacedDigit: true)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 4) {
                    Text("View in Series")
                        .font(.caption.weight(.medium))
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(Color.biliAccent)
            }
            .padding(AppSpacing.m)
            .appCardSurface(in: shape)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("downloads.bangumiArchiveEntry")
    }

    // MARK: - Series & Multi-Part Group Row (Mode 3)

    func seriesGroupRow(
        _ group: DownloadSeriesGroup,
        columnWidth: CGFloat?
    ) -> some View {
        let isExpanded = expandedGroupIDs.contains(group.id)
        let groupIDs = group.episodes.map(\.id)
        let allSelected = batchSelection.allSelected(in: groupIDs)
        let shape = RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)

        return VStack(alignment: .leading, spacing: 0) {
            seriesGroupHeaderContainer(
                group: group,
                isExpanded: isExpanded,
                allSelected: allSelected,
                groupIDs: groupIDs,
                columnWidth: columnWidth
            )

            if isExpanded {
                Divider()
                    .padding(.horizontal, AppSpacing.m)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(group.episodes.enumerated()), id: \.element.id) { index, episode in
                        if index > 0 {
                            Divider()
                                .padding(.leading, AppSpacing.m)
                        }
                        seriesEpisodeRow(episode, in: group)
                    }
                }
                .padding(.vertical, AppSpacing.xs)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .appCardSurface(in: shape)
        .overlay {
            if isSelectionMode, allSelected {
                shape.strokeBorder(Color.biliAccent, lineWidth: 1.5)
            }
        }
        .contentShape(.contextMenuPreview, shape)
    }

    private func seriesGroupHeaderContainer(
        group: DownloadSeriesGroup,
        isExpanded: Bool,
        allSelected: Bool,
        groupIDs: [String],
        columnWidth: CGFloat?
    ) -> some View {
        let playable = group.episodes.filter { !brokenIDs.contains($0.id) }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: AppSpacing.s) {
                if isSelectionMode {
                    Button {
                        batchSelection.toggleGroup(groupIDs)
                    } label: {
                        selectionCheckbox(isSelected: allSelected)
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, AppSpacing.m)
                }

                Button {
                    toggleSeriesExpanded(group.id)
                } label: {
                    seriesGroupHeaderCard(
                        group,
                        isExpanded: isExpanded,
                        columnWidth: columnWidth,
                        leadingInset: isSelectionMode ? 0 : AppSpacing.m
                    )
                }
                .buttonStyle(.plain)
            }
            .overlay(alignment: .topTrailing) {
                if !isSelectionMode {
                    rowMenuButton {
                        seriesGroupActions(group, isExpanded: isExpanded)
                    }
                }
            }
            .contextMenu {
                if !isSelectionMode {
                    seriesGroupActions(group, isExpanded: isExpanded)
                }
            }

            if !isSelectionMode, let first = playable.first {
                HStack(spacing: AppSpacing.s) {
                    Button {
                        open(first, in: playable, queueTitle: group.title)
                    } label: {
                        Label("Play Queue", systemImage: "play.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .buttonBorderShape(.capsule)
                    .tint(.biliAccent)

                    Spacer(minLength: 0)

                    Button {
                        toggleSeriesExpanded(group.id)
                    } label: {
                        HStack(spacing: 4) {
                            Text(isExpanded ? LocalizedStringKey("Collapse") : LocalizedStringKey("Expand"))
                                .font(.caption.weight(.medium))
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, AppSpacing.m)
                .padding(.bottom, AppSpacing.m)
            }
        }
    }

    private func seriesGroupHeaderCard(
        _ group: DownloadSeriesGroup,
        isExpanded: Bool,
        columnWidth: CGFloat?,
        leadingInset: CGFloat
    ) -> some View {
        let width = coverWidth(columnWidth: columnWidth)
        let height = coverHeight(for: width)
        let episodeCountText = String(format: String(localized: "%d episodes"), group.episodes.count)
        let metaText: String = if let subtitle = group.subtitle, !subtitle.isEmpty {
            "\(subtitle) / \(episodeCountText)"
        } else if group.isBangumiSeason {
            "\(String(localized: "Bangumi")) / \(episodeCountText)"
        } else {
            episodeCountText
        }

        return HStack(alignment: .top, spacing: RowGeometry.coverToTextSpacing) {
            seriesStackedCover(group: group, width: width, height: height)

            VStack(alignment: .leading, spacing: 5) {
                Text(group.title)
                    .appFont(.libraryRowTitle)
                    .fontWeight(.medium)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .padding(.trailing, isSelectionMode ? 0 : Self.trailingMenuTitleInset)

                Spacer(minLength: 2)

                Text(metaText)
                    .appFont(.libraryRowMeta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(byteString(group.totalBytes))
                        .monospacedDigit()
                        .lineLimit(1)
                    if group.brokenCount > 0 {
                        HStack(spacing: 2) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .accessibilityHidden(true)
                            Text(verbatim: "\(group.brokenCount)")
                                .monospacedDigit()
                        }
                        .foregroundStyle(.red)
                    }
                    Spacer(minLength: 4)
                    if isSelectionMode {
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    }
                }
                .appFont(.libraryRowMeta)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: height + 4, alignment: .leading)
        }
        .padding(.leading, leadingInset)
        .padding(.trailing, AppSpacing.m)
        .padding(.vertical, AppSpacing.m)
        .contentShape(Rectangle())
    }

    private func seriesStackedCover(
        group: DownloadSeriesGroup,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: AppRadius.thumbnail, style: .continuous)
                .fill(AppFill.inset)
                .frame(width: max(0, width - 12), height: height)
                .offset(x: 6, y: -4)

            downloadRowCover(
                coverURL: group.coverURL,
                width: width,
                height: height
            )

            HStack(spacing: 3) {
                Image(systemName: group.isBangumiSeason ? "tv.fill" : "rectangle.stack.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .accessibilityHidden(true)
                Text(verbatim: "\(group.episodes.count)")
                    .appFont(.overlayBadge, monospacedDigit: true)
                    .fontWeight(.semibold)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                .black.opacity(0.74),
                in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous)
            )
            .padding(5)
        }
        .padding(.top, 4)
    }

    private func seriesEpisodeRow(
        _ episode: DownloadedVideo,
        in group: DownloadSeriesGroup
    ) -> some View {
        let isBroken = brokenIDs.contains(episode.id)
        let isSelected = batchSelection.contains(episode.id)
        let shortTitle = Self.episodeShortTitle(for: episode, in: group)

        return HStack(alignment: .center, spacing: AppSpacing.s) {
            Button {
                if isSelectionMode {
                    batchSelection.toggle(episode.id)
                } else {
                    open(episode, in: group.episodes, queueTitle: group.title)
                }
            } label: {
                HStack(alignment: .top, spacing: AppSpacing.s) {
                    if isSelectionMode {
                        selectionCheckbox(isSelected: isSelected)
                            .padding(.top, 2)
                    } else {
                        Image(systemName: isBroken ? "exclamationmark.triangle.fill" : "play.circle.fill")
                            .font(.callout)
                            .foregroundStyle(isBroken ? Color.red : Color.biliAccent)
                            .padding(.top, 2)
                            .accessibilityHidden(true)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(shortTitle)
                            .appFont(.libraryRowMeta)
                            .fontWeight(.medium)
                            .foregroundStyle(isBroken ? .secondary : .primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        HStack(spacing: 6) {
                            qualityBadge(episode.qualityLabel)
                                .fixedSize()
                            if episode.durationSeconds > 0 {
                                Text(FormatUtils.duration(episode.durationSeconds))
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }
                            Text(byteString(episode.fileSizeBytes))
                                .monospacedDigit()
                                .lineLimit(1)
                            if isBroken {
                                Text("Missing files")
                                    .foregroundStyle(.red)
                                    .lineLimit(1)
                            }
                        }
                        .appFont(.libraryRowFooter)
                        .foregroundStyle(.secondary)

                        if let fraction = episode.watchedFraction {
                            ProgressView(value: min(max(fraction, 0), 1))
                                .tint(.biliAccent)
                                .frame(maxWidth: 140)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, AppSpacing.s)
                .padding(.leading, AppSpacing.m)
                .padding(.trailing, isSelectionMode ? AppSpacing.m : 0)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !isSelectionMode {
                Menu {
                    completedActions(episode, in: group.episodes)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, AppSpacing.xs)
                .accessibilityLabel(Text("Download actions"))
            }
        }
        .contextMenu {
            if !isSelectionMode {
                completedActions(episode, in: group.episodes)
            }
        }
    }

    @ViewBuilder
    private func seriesGroupActions(_ group: DownloadSeriesGroup, isExpanded: Bool) -> some View {
        let playable = group.episodes.filter { !brokenIDs.contains($0.id) }
        if let first = playable.first {
            Button {
                open(first, in: playable, queueTitle: group.title)
            } label: {
                Label("Play Queue", systemImage: "play.fill")
            }
        }
        Button {
            toggleSeriesExpanded(group.id)
        } label: {
            Label(
                isExpanded ? LocalizedStringKey("Collapse") : LocalizedStringKey("Expand"),
                systemImage: isExpanded ? "chevron.up" : "chevron.down"
            )
        }
        Button(role: .destructive) {
            pendingGroupDelete = group
        } label: {
            Label("Delete All", systemImage: "trash")
        }
    }

    private func toggleSeriesExpanded(_ id: String) {
        withAnimation(.easeInOut(duration: 0.2)) {
            if expandedGroupIDs.contains(id) {
                expandedGroupIDs.remove(id)
            } else {
                expandedGroupIDs.insert(id)
            }
        }
    }

    private func selectionCheckbox(isSelected: Bool) -> some View {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .foregroundStyle(isSelected ? AnyShapeStyle(Color.biliAccent) : AnyShapeStyle(.tertiary))
            .frame(width: 24, height: 24)
            .accessibilityHidden(true)
    }

    // MARK: - Export & Mutation Actions

    func presentExport(_ item: DownloadedVideo) {
        guard exportRequest == nil else { return }
        do {
            let source = try exports.source(snapshot: item.fileSnapshot, title: item.title)
            exportRequest = ExportPresentation(source: source)
        } catch {
            if error as? ExportFailure == .sourceUnavailable {
                brokenIDs.insert(item.id)
            }
            exportError = error.localizedDescription
        }
    }

    func presentSaveToFiles(_ artifact: ExportArtifact) {
        guard saveRequest == nil, exports.savingArtifactID == nil else { return }
        guard FileManager.default.fileExists(atPath: artifact.fileURL.path) else {
            exports.discard(id: artifact.id)
            exportError = ExportFailure.invalidOutput.errorDescription
            return
        }
        saveRequest = ExportSavePresentation(id: artifact.id, fileURL: artifact.fileURL)
    }

    func requestMutation(_ item: DownloadedVideo, redownload: Bool) {
        if exports.sourceIsLocked(downloadID: item.id) {
            mutationRequest = ExportMutationPresentation(
                downloadID: item.id, folderName: item.folderName, addedAt: item.addedAt, redownload: redownload
            )
        } else if redownload { performRedownload(item) } else { manager.delete(item) }
    }

    func settleMutation() {
        guard let request = mutationRequest else { return }
        mutationRequest = nil
        Task {
            await exports.cancelAndWaitForSource(downloadID: request.downloadID)
            guard let item = downloads.first(where: { $0.id == request.downloadID }),
                  item.folderName == request.folderName, item.addedAt == request.addedAt else { return }
            requestMutation(item, redownload: request.redownload)
        }
    }

    @ViewBuilder
    func completedActions(_ item: DownloadedVideo, in shown: [DownloadedVideo]) -> some View {
        Button { open(item, in: shown) } label: {
            Label("Play", systemImage: "play.fill")
        }
        Button { presentExport(item) } label: {
            Label("Export video", systemImage: "square.and.arrow.up")
        }
        .disabled(exports.hasActiveOperation || brokenIDs.contains(item.id))
        Button {
            redownload(item)
        } label: {
            Label("Re-download", systemImage: "arrow.clockwise")
        }
        Button(role: .destructive) {
            requestMutation(item, redownload: false)
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    func redownload(_ item: DownloadedVideo) {
        requestMutation(item, redownload: true)
    }

    func performRedownload(_ item: DownloadedVideo) {
        let aid = item.aid
        let cid = item.cid
        let bvid = item.bvid
        let title = item.title
        let cover = item.coverURL
        let owner = item.ownerName
        let duration = item.durationSeconds
        let quality = item.qualityCode
        let epId = Self.resolvedBangumiEpId(for: item)
        let ownerMid = item.ownerMid
        let ownerAvatarURL = item.ownerAvatarURL
        let isBangumi = item.isBangumi ?? (item.resolvedIsBangumi ? true : nil)
        let seasonId = item.seasonId
        let seasonTitle = item.seasonTitle
        let partIndex = item.partIndex
        let partTitle = item.partTitle
        guard manager.delete(item) else { return }
        Task {
            await manager.startDownload(
                aid: aid,
                cid: cid,
                bvid: bvid,
                title: title,
                coverURL: cover,
                ownerName: owner,
                durationSeconds: duration,
                quality: quality,
                epId: epId,
                ownerMid: ownerMid,
                ownerAvatarURL: ownerAvatarURL,
                isBangumi: isBangumi,
                seasonId: seasonId,
                seasonTitle: seasonTitle,
                partIndex: partIndex,
                partTitle: partTitle
            )
        }
    }
}

// MARK: - Uploader Avatar View

private struct UploaderAvatarView: View {
    let urlString: String?
    let name: String
    let size: CGFloat

    private var hasValidURL: Bool {
        guard let raw = urlString?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return false }
        return URL(string: raw) != nil
    }

    private var initialCharacter: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "U" }
        return String(first).uppercased()
    }

    var body: some View {
        if hasValidURL {
            AvatarImage(urlString: urlString, size: size)
        } else {
            ZStack {
                Circle()
                    .fill(Color.biliAccent.opacity(0.16))
                Text(verbatim: initialCharacter)
                    .font(.system(size: size * 0.44, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.biliAccent)
            }
            .frame(width: size, height: size)
        }
    }
}

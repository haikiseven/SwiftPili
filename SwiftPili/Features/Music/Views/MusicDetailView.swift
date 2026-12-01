import SwiftUI
import UIKit

struct MusicDetailView: View {
    let destination: MusicDestination
    var onNavigateAway: (() -> Void)?

    var body: some View {
        MusicDetailContent(destination: destination, onNavigateAway: onNavigateAway)
            .id(destination.reference)
    }
}

struct MusicDetailSheet: View {
    let destination: MusicDestination
    let dismiss: () -> Void
    var onNavigateAway: (() -> Void)?

    var body: some View {
        NavigationStack {
            MusicDetailView(
                destination: destination,
                onNavigateAway: onNavigateAway ?? dismiss
            )
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: dismiss)
                }
            }
        }
        .appAdaptiveSheet(compactDetents: [.medium, .large], padSizing: .form)
        .accentContentBoundary()
    }
}

private struct MusicDetailContent: View {
    let destination: MusicDestination
    var onNavigateAway: (() -> Void)?
    @State private var model: MusicDetailViewModel
    @State private var isWidescreenCover = false
    @State private var showCopiedFeedback = false
    @State private var copyFeedbackTask: Task<Void, Never>?
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(\.colorScheme) private var colorScheme

    init(destination: MusicDestination, onNavigateAway: (() -> Void)? = nil) {
        self.destination = destination
        self.onNavigateAway = onNavigateAway
        _model = State(initialValue: MusicDetailViewModel(reference: destination.reference))
    }

    private var resolvedTitle: String {
        if let title = nonblank(model.detail?.cleanTitle) {
            return title
        }
        return nonblank(destination.cleanedTitleSeed) ?? String(localized: "Music")
    }

    private var resolvedSearchKeyword: String {
        if let detail = model.detail {
            return detail.inAppSearchKeyword
        }
        return nonblank(destination.cleanedTitleSeed) ?? destination.reference.musicID
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                heroHeader
                primaryActionRow

                if let detail = model.detail {
                    detailSections(detail)
                } else if model.isLoading || !model.hasAttemptedLoad {
                    loadingSection
                } else {
                    failureContent
                }
            }
            .frame(maxWidth: 620, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Music")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarItems }
        .task { await model.load() }
        .onDisappear {
            copyFeedbackTask?.cancel()
            model.cancel()
        }
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItem(placement: onNavigateAway == nil ? .topBarTrailing : .topBarLeading) {
            Menu {
                ShareLink(item: destination.officialURL) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                Button {
                    copyToPasteboard(destination.officialURL.absoluteString)
                } label: {
                    Label("Copy Music Link", systemImage: "link")
                }
                Divider()
                if onNavigateAway == nil, let originVideoID = destination.originVideoID {
                    Button {
                        _ = coordinator.navigateToVideo(VideoRouteTarget(videoID: originVideoID))
                    } label: {
                        Label("Open Source Video", systemImage: "play.circle")
                    }
                }
                Button {
                    navigateToRoute(.inAppWeb(destination.officialURL))
                } label: {
                    Label("Open Official Page", systemImage: "globe")
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel(Text("More"))
        }
    }

    // MARK: - Apple Music Style Hero Header (Zero Black Bars)

    private var heroHeader: some View {
        VStack(spacing: 14) {
            artworkView
            titleAndMetaStack
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
    }

    @ViewBuilder
    private var artworkView: some View {
        if let rawCover = nonblank(model.detail?.mvCover) {
            let coverURL = rawCover.httpsURL
            if isWidescreenCover {
                widescreenArtwork(urlString: coverURL)
            } else {
                squareArtwork(urlString: coverURL)
            }
        } else {
            placeholderArtwork
        }
    }

    private func squareArtwork(urlString: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return CoverImage(
            urlString: urlString,
            displaySize: CGSize(width: 168, height: 168),
            contentMode: .fill,
            onLoadedImage: { image in
                let wide = MusicCoverAspectPolicy.isWidescreen(size: image.size)
                if wide != isWidescreenCover {
                    isWidescreenCover = wide
                }
            }
        )
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(AppStroke.cardBorder(for: colorScheme), lineWidth: AppStroke.hairlineWidth)
        }
        .shadow(color: .black.opacity(0.16), radius: 12, x: 0, y: 6)
    }

    private func widescreenArtwork(urlString: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
        return CoverImage(
            urlString: urlString,
            contentMode: .fill,
            fillsOfferedBox: true,
            onLoadedImage: { image in
                let wide = MusicCoverAspectPolicy.isWidescreen(size: image.size)
                if wide != isWidescreenCover {
                    isWidescreenCover = wide
                }
            }
        )
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .frame(maxWidth: 360)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(AppStroke.cardBorder(for: colorScheme), lineWidth: AppStroke.hairlineWidth)
        }
        .shadow(color: .black.opacity(0.14), radius: 10, x: 0, y: 5)
    }

    private var placeholderArtwork: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return ZStack {
            shape.fill(AppFill.card)
            Image(systemName: "music.note")
                .font(.system(size: 42, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(width: 140, height: 140)
        .overlay {
            shape.strokeBorder(AppStroke.cardBorder(for: colorScheme), lineWidth: AppStroke.hairlineWidth)
        }
    }

    private var titleAndMetaStack: some View {
        VStack(spacing: 6) {
            Text(resolvedTitle)
                .font(.title3.weight(.bold))
                .multilineTextAlignment(.center)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .contextMenu { titleContextMenu }

            if let artistText = nonblank(model.detail?.artistText) {
                Button {
                    openPrimaryArtist(artistText: artistText)
                } label: {
                    HStack(spacing: 4) {
                        Text(artistText)
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.biliAccent)
                }
                .buttonStyle(.plain)
            }

            if let detail = model.detail {
                metaBadgesRow(detail)
            }
        }
        .padding(.horizontal, 8)
    }

    @ViewBuilder
    private func metaBadgesRow(_ detail: MusicDetail) -> some View {
        let rank = detail.cleanRank
        let listenCount = (detail.listenPv ?? 0) > 0 ? FormatUtils.viewCount(detail.listenPv ?? 0) : nil
        if rank != nil || listenCount != nil {
            HStack(spacing: 8) {
                if let rank {
                    Text(rank)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.biliAccent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.biliAccent.opacity(0.12), in: Capsule())
                }
                if let listenCount {
                    Text(String(format: String(localized: "%@ uses"), listenCount))
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 2)
        }
    }

    // MARK: - Primary Action Row (In-App Jump + Copy)

    private var primaryActionRow: some View {
        HStack(spacing: 10) {
            if let detail = model.detail, let mvVideoID = detail.mvVideoID {
                mvPrimaryButton(detail: detail, videoID: mvVideoID)
                inAppSearchSecondaryButton
            } else {
                inAppSearchPrimaryButton
            }
            copyMenuButton
        }
        .frame(maxWidth: .infinity)
    }

    private func mvPrimaryButton(detail: MusicDetail, videoID: VideoID) -> some View {
        Button {
            openVideo(
                videoID: videoID,
                title: detail.cleanTitle,
                coverURL: nonblank(detail.mvCover)?.httpsURL ?? "",
                ownerName: detail.artistText ?? ""
            )
        } label: {
            Label("Watch MV", systemImage: "play.fill")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
    }

    private var inAppSearchPrimaryButton: some View {
        Button {
            navigateToRoute(.search(.all, keyword: resolvedSearchKeyword))
        } label: {
            Label("Search in App", systemImage: "magnifyingglass")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
    }

    private var inAppSearchSecondaryButton: some View {
        Button {
            navigateToRoute(.search(.all, keyword: resolvedSearchKeyword))
        } label: {
            Label("Search in App", systemImage: "magnifyingglass")
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 4)
                .padding(.vertical, 5)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
    }

    private var copyMenuButton: some View {
        Menu {
            copyMenuItems
        } label: {
            Label(
                showCopiedFeedback ? LocalizedStringKey("Copied") : LocalizedStringKey("Copy"),
                systemImage: showCopiedFeedback ? "checkmark" : "doc.on.doc"
            )
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 4)
            .padding(.vertical, 5)
            .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
    }

    @ViewBuilder
    private var copyMenuItems: some View {
        Button {
            copyToPasteboard(resolvedTitle)
        } label: {
            Label("Copy Song Title", systemImage: "music.note")
        }

        if let detail = model.detail, nonblank(detail.artistText) != nil {
            Button {
                copyToPasteboard(detail.formattedArtistAndTitle)
            } label: {
                Label("Copy Artist & Title", systemImage: "person.text.rectangle")
            }
        }

        if let album = nonblank(model.detail?.album) {
            Button {
                copyToPasteboard(album)
            } label: {
                Label("Copy Album", systemImage: "opticaldisc")
            }
        }

        Divider()

        Button {
            copyToPasteboard(destination.officialURL.absoluteString)
        } label: {
            Label("Copy Music Link", systemImage: "link")
        }
    }

    @ViewBuilder
    private var titleContextMenu: some View {
        Button {
            copyToPasteboard(resolvedTitle)
        } label: {
            Label("Copy Song Title", systemImage: "doc.on.doc")
        }
        if let detail = model.detail, nonblank(detail.artistText) != nil {
            Button {
                copyToPasteboard(detail.formattedArtistAndTitle)
            } label: {
                Label("Copy Artist & Title", systemImage: "person.text.rectangle")
            }
        }
        Button {
            navigateToRoute(.search(.all, keyword: resolvedSearchKeyword))
        } label: {
            Label("Search in App", systemImage: "magnifyingglass")
        }
    }

    // MARK: - Detail Sections

    @ViewBuilder
    private func detailSections(_ detail: MusicDetail) -> some View {
        artistsSection(detail)
        metadataCardSection(detail)
        if !model.recommendedVideos.isEmpty {
            recommendedVideosSection
        }
    }

    @ViewBuilder
    private func artistsSection(_ detail: MusicDetail) -> some View {
        let artists = detail.displayArtists
        if !artists.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                sectionHeader("Artists")
                VStack(spacing: 0) {
                    ForEach(Array(artists.enumerated()), id: \.offset) { index, artist in
                        artistButtonRow(artist)
                        if index < artists.count - 1 {
                            Divider().padding(.leading, 64)
                        }
                    }
                }
                .background(cardSurface)
            }
        }
    }

    private func artistButtonRow(_ artist: MusicDetail.Artist) -> some View {
        let name = nonblank(artist.name) ?? ""
        let mid = artist.mid ?? 0
        return Button {
            if mid > 0 {
                navigateToRoute(.userSpace(mid))
            } else if !name.isEmpty {
                navigateToRoute(.search(.all, keyword: name))
            }
        } label: {
            HStack(spacing: 12) {
                AvatarImage(urlString: artist.face, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .appFont(.screenOwner)
                        .foregroundStyle(.primary)
                    if let identity = artist.cleanIdentity {
                        Text(identity)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: mid > 0 ? "chevron.right" : "magnifyingglass")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if !name.isEmpty {
                Button {
                    copyToPasteboard(name)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                Button {
                    navigateToRoute(.search(.all, keyword: name))
                } label: {
                    Label("Search in App", systemImage: "magnifyingglass")
                }
            }
        }
    }

    @ViewBuilder
    private func metadataCardSection(_ detail: MusicDetail) -> some View {
        let album = nonblank(detail.album)
        let source = nonblank(detail.musicSource)
        if album != nil || source != nil {
            VStack(spacing: 0) {
                if let album {
                    metadataRow(title: "Album", value: album, icon: "opticaldisc")
                }
                if album != nil && source != nil {
                    Divider().padding(.leading, 44)
                }
                if let source {
                    metadataRow(title: "Music Source", value: source, icon: "waveform")
                }
            }
            .background(cardSurface)
        }
    }

    private func metadataRow(title: LocalizedStringKey, value: String, icon: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: 22)
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .contextMenu {
            Button {
                copyToPasteboard(value)
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
            Button {
                navigateToRoute(.search(.all, keyword: value))
            } label: {
                Label("Search in App", systemImage: "magnifyingglass")
            }
        }
    }

    // MARK: - In-App Videos Using This Music

    private var recommendedVideosSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionHeader("Videos Using This Music")
                Spacer()
                Button {
                    navigateToRoute(.search(.all, keyword: resolvedSearchKeyword))
                } label: {
                    HStack(spacing: 3) {
                        Text("Search More Videos")
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Color.biliAccent)
                }
                .buttonStyle(.plain)
            }

            VStack(spacing: 10) {
                ForEach(model.recommendedVideos) { item in
                    recommendedVideoRow(item)
                }
            }
        }
    }

    @ViewBuilder
    private func recommendedVideoRow(_ item: MusicRecommendVideo) -> some View {
        if let videoID = item.videoID {
            Button {
                openVideo(
                    videoID: videoID,
                    title: item.cleanTitle,
                    coverURL: item.coverURL,
                    ownerName: item.cleanOwnerName
                )
            } label: {
                VideoCardView(
                    title: item.cleanTitle,
                    sources: VideoCoverSources(widescreen: item.coverURL),
                    duration: item.duration ?? 0,
                    ownerName: item.cleanOwnerName,
                    viewCount: item.play ?? 0
                )
                .padding(8)
                .background(cardSurface)
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button {
                    copyToPasteboard(item.cleanTitle)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                if let mid = item.mid, mid > 0 {
                    Button {
                        navigateToRoute(.userSpace(mid))
                    } label: {
                        Label("UP Space", systemImage: "person.circle")
                    }
                }
            }
        }
    }

    private var loadingSection: some View {
        HStack {
            Spacer()
            ProgressView()
                .controlSize(.regular)
                .padding(.vertical, 28)
                .accessibilityLabel("Loading music information")
            Spacer()
        }
    }

    private var failureContent: some View {
        ContentUnavailableView {
            Label("Load Failed", systemImage: "exclamationmark.triangle")
        } description: {
            if let failure = model.failure {
                Text(failure)
            }
        } actions: {
            Button("Retry") {
                Task { await model.load() }
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Helpers & Navigation

    private func sectionHeader(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
    }

    private var cardSurface: some View {
        let shape = RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
        return shape
            .fill(AppFill.card)
            .overlay {
                shape.strokeBorder(AppStroke.cardBorder(for: colorScheme), lineWidth: AppStroke.hairlineWidth)
            }
    }

    private func openPrimaryArtist(artistText: String) {
        if let artists = model.detail?.displayArtists,
           artists.count == 1,
           let mid = artists.first?.mid,
           mid > 0 {
            navigateToRoute(.userSpace(mid))
        } else {
            navigateToRoute(.search(.all, keyword: artistText))
        }
    }

    private func openVideo(
        videoID: VideoID,
        title: String,
        coverURL: String,
        ownerName: String
    ) {
        let target = VideoRouteTarget(
            videoID: videoID,
            preview: PortraitPagingPreview(
                title: title,
                coverURL: coverURL,
                ownerName: ownerName
            )
        )
        if coordinator.navigateToVideo(target) {
            onNavigateAway?()
        }
    }

    private func navigateToRoute(_ route: Route) {
        onNavigateAway?()
        coordinator.navigate(to: route)
    }

    private func copyToPasteboard(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        UIPasteboard.general.string = trimmed
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        showCopiedFeedback = true
        copyFeedbackTask?.cancel()
        copyFeedbackTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            showCopiedFeedback = false
        }
    }

    private func nonblank(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }
}

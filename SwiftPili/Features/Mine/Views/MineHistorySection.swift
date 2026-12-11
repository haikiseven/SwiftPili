import SwiftUI

struct MineHistorySection: View {
    let viewModel: MineViewModel
    @Environment(AppCoordinator.self) private var coordinator

    var body: some View {
        let account = viewModel.historyAccount
        Section {
            if viewModel.history.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("No Watch History")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            } else {
                ForEach(viewModel.history.prefix(3)) { item in
                    ZoomSourceButton(id: item.id, isEnabled: HistoryItemRouting.destination(for: item) != nil) { zoom in
                        HistoryItemRouting.open(item, in: coordinator, account: account, zoom: zoom)
                    } label: {
                        historyRow(item)
                            .contentShape(Rectangle())
                    }
                }
            }
        } header: {
            HStack(alignment: .firstTextBaseline) {
                Text("Recent History")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.primary)
                    .textCase(nil)
                Spacer()
                Button {
                    coordinator.navigate(to: .history)
                } label: {
                    HStack(spacing: 3) {
                        Text("See All")
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Color.biliAccent)
                    .textCase(nil)
                }
                .buttonStyle(.plain)
            }
            .padding(.bottom, 2)
        }
        .listRowBackground(AppFill.card)
    }

    private static let coverWidth: CGFloat = 112

    private func historyRow(_ item: HistoryResult.HistoryItem) -> some View {
        let coverHeight = CoverPresentationStore.shared.presentation.height(forWidth: Self.coverWidth)
        let progressFraction: Double? = if item.duration > 0, item.progress != 0 {
            FormatUtils.historyProgressFraction(progress: item.progress, duration: item.duration)
        } else {
            nil
        }
        return HStack(alignment: .top, spacing: RowGeometry.coverToTextSpacing) {
            ZStack(alignment: .bottomTrailing) {
                VideoCoverImage(sources: HistoryItemRouting.coverSources(for: item), width: Self.coverWidth)
                    .videoCoverFrame(cornerRadius: AppRadius.control)

                if let progressFraction {
                    CoverWatchProgressBar(
                        progress: progressFraction,
                        width: Self.coverWidth,
                        height: coverHeight
                    )
                }

                if item.duration > 0 {
                    Text(FormatUtils.duration(item.duration))
                        .appFont(.overlayBadge, monospacedDigit: true)
                        .fontWeight(.medium)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            .black.opacity(0.72),
                            in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous)
                        )
                        .padding(4)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .appFont(.messageTitle)
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 0)

                HStack(spacing: 8) {
                    if !item.attribution.isEmpty {
                        Text(item.attribution)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if !item.attribution.isEmpty, item.viewAt > 0 {
                        Spacer(minLength: 8)
                    }
                    if item.viewAt > 0 {
                        Text(FormatUtils.timeAgo(from: item.viewAt))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .appFont(.messageMeta)
            }
            .frame(maxWidth: .infinity, minHeight: coverHeight, alignment: .leading)
        }
        .padding(.vertical, 4)
    }
}

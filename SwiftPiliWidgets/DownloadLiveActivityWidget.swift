import ActivityKit
import SwiftUI
import WidgetKit

private enum DownloadLiveActivityPalette {
    static let brandPink = Color(red: 0.984, green: 0.447, blue: 0.600)

    static func accentColor(for status: DownloadActivityStatus) -> Color {
        switch status {
        case .downloading: brandPink
        case .paused: .orange
        case .completed: .green
        case .failed: .red
        }
    }

    static func symbolName(for status: DownloadActivityStatus) -> String {
        switch status {
        case .downloading: "arrow.down.circle.fill"
        case .paused: "pause.circle.fill"
        case .completed: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    static func statusLabel(for status: DownloadActivityStatus) -> String {
        switch status {
        case .downloading: String(localized: "Downloading")
        case .paused: String(localized: "Paused")
        case .completed: String(localized: "Completed")
        case .failed: String(localized: "Failed")
        }
    }
}

struct DownloadLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            DownloadLockScreenBannerView(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.78))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(DownloadActivityAttributes.deepLinkURL)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    DownloadExpandedLeadingView(state: context.state)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    DownloadExpandedTrailingView(state: context.state)
                }
                DynamicIslandExpandedRegion(.center) {
                    DownloadExpandedCenterView(state: context.state)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    DownloadExpandedBottomView(state: context.state)
                }
            } compactLeading: {
                DownloadCompactLeadingView(status: context.state.status)
            } compactTrailing: {
                DownloadCompactTrailingView(state: context.state)
            } minimal: {
                DownloadMinimalRingView(state: context.state)
            }
            .keylineTint(DownloadLiveActivityPalette.accentColor(for: context.state.status))
            .widgetURL(DownloadActivityAttributes.deepLinkURL)
        }
    }
}

private struct DownloadLockScreenBannerView: View {
    let state: DownloadActivityContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DownloadBannerHeaderView(state: state)
            DownloadProgressBarView(state: state)
            DownloadBannerFooterView(state: state)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .foregroundStyle(.white)
        .accessibilityElement(children: .combine)
        .accessibilityHint(String(localized: "Open Offline Downloads"))
    }
}

private struct DownloadBannerHeaderView: View {
    let state: DownloadActivityContentState

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: DownloadLiveActivityPalette.symbolName(for: state.status))
                .font(.title3)
                .foregroundStyle(DownloadLiveActivityPalette.accentColor(for: state.status))

            Text(resolvedTitle)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)

            if !state.currentQualityLabel.isEmpty {
                DownloadQualityBadgeView(label: state.currentQualityLabel)
            }

            Spacer(minLength: 4)

            Text("\(state.percentValue)%")
                .font(.subheadline.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(DownloadLiveActivityPalette.accentColor(for: state.status))
        }
    }

    private var resolvedTitle: String {
        state.currentTitle.isEmpty
            ? DownloadLiveActivityPalette.statusLabel(for: state.status)
            : state.currentTitle
    }
}

private struct DownloadBannerFooterView: View {
    let state: DownloadActivityContentState

    var body: some View {
        HStack(spacing: 6) {
            Text(summaryText)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.76))
                .lineLimit(1)

            Spacer(minLength: 8)

            if let speed = state.formattedSpeed {
                Text(speed)
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.9))
            } else {
                Text(DownloadLiveActivityPalette.statusLabel(for: state.status))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(DownloadLiveActivityPalette.accentColor(for: state.status))
            }
        }
    }

    private var summaryText: String {
        "\(state.batchCountLabel) • \(state.formattedBytesSummary)"
    }
}

private struct DownloadProgressBarView: View {
    let state: DownloadActivityContentState

    var body: some View {
        ProgressView(value: state.clampedProgress, total: 1.0)
            .progressViewStyle(.linear)
            .tint(DownloadLiveActivityPalette.accentColor(for: state.status))
    }
}

private struct DownloadQualityBadgeView: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.white.opacity(0.16), in: Capsule())
            .lineLimit(1)
    }
}

private struct DownloadExpandedLeadingView: View {
    let state: DownloadActivityContentState

    var body: some View {
        Image(systemName: DownloadLiveActivityPalette.symbolName(for: state.status))
            .font(.title2)
            .foregroundStyle(DownloadLiveActivityPalette.accentColor(for: state.status))
            .padding(.leading, 4)
            .accessibilityLabel(DownloadLiveActivityPalette.statusLabel(for: state.status))
    }
}

private struct DownloadExpandedTrailingView: View {
    let state: DownloadActivityContentState

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text("\(state.percentValue)%")
                .font(.subheadline.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(DownloadLiveActivityPalette.accentColor(for: state.status))
            Text(state.batchCountLabel)
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.trailing, 4)
    }
}

private struct DownloadExpandedCenterView: View {
    let state: DownloadActivityContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(state.currentTitle.isEmpty ? String(localized: "Offline Downloads") : state.currentTitle)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Text(subtitleText)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var subtitleText: String {
        let statusText = DownloadLiveActivityPalette.statusLabel(for: state.status)
        guard !state.currentQualityLabel.isEmpty else { return statusText }
        return "\(state.currentQualityLabel) • \(statusText)"
    }
}

private struct DownloadExpandedBottomView: View {
    let state: DownloadActivityContentState

    var body: some View {
        VStack(spacing: 6) {
            DownloadProgressBarView(state: state)
            HStack {
                Text(state.formattedBytesSummary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let speed = state.formattedSpeed {
                    Text(speed)
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                }
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }
}

private struct DownloadCompactLeadingView: View {
    let status: DownloadActivityStatus

    var body: some View {
        Image(systemName: DownloadLiveActivityPalette.symbolName(for: status))
            .font(.caption)
            .foregroundStyle(DownloadLiveActivityPalette.accentColor(for: status))
            .accessibilityLabel(DownloadLiveActivityPalette.statusLabel(for: status))
    }
}

private struct DownloadCompactTrailingView: View {
    let state: DownloadActivityContentState

    var body: some View {
        if state.status == .completed {
            Image(systemName: "checkmark")
                .font(.caption2.weight(.bold))
                .foregroundStyle(DownloadLiveActivityPalette.accentColor(for: .completed))
                .accessibilityLabel(DownloadLiveActivityPalette.statusLabel(for: .completed))
        } else {
            Text("\(state.percentValue)%")
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(DownloadLiveActivityPalette.accentColor(for: state.status))
        }
    }
}

private struct DownloadMinimalRingView: View {
    let state: DownloadActivityContentState

    var body: some View {
        Gauge(value: state.clampedProgress, in: 0...1) {
            Image(systemName: "arrow.down")
        } currentValueLabel: {
            Image(systemName: minimalIconName)
                .font(.system(size: 8, weight: .bold))
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .tint(DownloadLiveActivityPalette.accentColor(for: state.status))
        .accessibilityLabel(DownloadLiveActivityPalette.statusLabel(for: state.status))
        .accessibilityValue("\(state.percentValue)%")
    }

    private var minimalIconName: String {
        switch state.status {
        case .downloading: "arrow.down"
        case .paused: "pause.fill"
        case .completed: "checkmark"
        case .failed: "exclamationmark"
        }
    }
}

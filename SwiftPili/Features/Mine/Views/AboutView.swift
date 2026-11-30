import SwiftUI
import UIKit

struct AboutView: View {
    private let info = AppBuildInfo.current
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.openURL) private var openURL

    @State private var updateVM = AboutUpdateViewModel()
    @State private var didCopySourceURL = false
    @State private var showInstallerFallbackAlert = false

    var body: some View {
        List {
            headerSection
            projectSection
                .listRowBackground(AppFill.card)
            updatesAndSideloadSection
                .listRowBackground(AppFill.card)
            versionSection
                .listRowBackground(AppFill.card)
            acknowledgmentsSection
                .listRowBackground(AppFill.card)
        }
        .readableFormWidth()
        .accentContentBoundary()
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Source URL copied to clipboard", isPresented: $showInstallerFallbackAlert) {
            Button("OK", role: .cancel) {}
        }
    }
}

// MARK: - Sections

private extension AboutView {
    var headerSection: some View {
        Section {
            VStack(spacing: 8) {
                appIcon
                Text(verbatim: info.displayName)
                    .font(.title2.weight(.semibold))
                if let versionSummary = headerVersionSummary {
                    Text(verbatim: versionSummary)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Text("Native iOS / iPadOS Bilibili client built with Swift 6.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .accessibilityElement(children: .combine)
            .listRowBackground(Color.clear)
        }
    }

    var headerVersionSummary: String? {
        SettingsSummaryFormatter.join([
            info.version,
            info.gitCommit,
        ]).isEmpty ? nil : SettingsSummaryFormatter.join([
            info.version,
            info.gitCommit,
        ])
    }

    var appIcon: some View {
        let image = AppBuildInfo.safeAppIconImage(
            activeAlternateIconName: UIApplication.shared.alternateIconName,
            isDark: colorScheme == .dark,
            side: 88 * max(displayScale, 2)
        )
        return Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .frame(width: 88, height: 88)
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.panel, style: .continuous))
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.32 : 0.10), radius: 8, y: 3)
            .accessibilityHidden(true)
    }

    var projectSection: some View {
        Section("Project & Feedback") {
            Link(destination: SwiftPiliProjectLinks.repositoryURL) {
                externalLinkRow(
                    title: "GitHub Repository & Star",
                    subtitle: "haikiseven/SwiftPili",
                    symbol: "star.circle",
                    tint: .yellow
                )
            }

            ShareLink(
                item: SwiftPiliProjectLinks.repositoryURL,
                subject: Text("SwiftPili"),
                message: Text("SwiftPili — Native iOS / iPadOS Bilibili Client")
            ) {
                HStack(spacing: 12) {
                    SettingsIcon(symbol: "square.and.arrow.up", tint: .blue)
                    Text("Share SwiftPili")
                        .foregroundStyle(.primary)
                    Spacer()
                }
            }

            Link(destination: SwiftPiliProjectLinks.issuesURL) {
                externalLinkRow(
                    title: "Report Issue & Suggestions",
                    subtitle: nil,
                    symbol: "exclamationmark.bubble",
                    tint: .orange
                )
            }

            Link(destination: SwiftPiliProjectLinks.licenseURL) {
                LabeledContent {
                    Text(verbatim: "GPL-3.0")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } label: {
                    Label {
                        Text("Open Source License")
                            .foregroundStyle(.primary)
                    } icon: {
                        SettingsIcon(symbol: "doc.text", tint: .indigo)
                    }
                }
            }
        }
        .tint(.primary)
    }

    var updatesAndSideloadSection: some View {
        Section("Updates & Sideload Source") {
            checkUpdatesButton
            updateResultRow
            copySourceButton
            ForEach(SideloadInstallerTarget.allCases) { installer in
                sideloadInstallerRow(installer)
            }
        }
    }

    var checkUpdatesButton: some View {
        Button {
            Task { await updateVM.checkLatestRelease(info: info) }
        } label: {
            HStack(spacing: 12) {
                SettingsIcon(symbol: "arrow.triangle.2.circlepath.circle", tint: .green)
                Text("Check for GitHub Release Updates")
                    .foregroundStyle(.primary)
                Spacer()
                updateTrailingAccessory
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(updateVM.state == .checking)
    }

    @ViewBuilder
    var updateTrailingAccessory: some View {
        switch updateVM.state {
        case .idle:
            EmptyView()
        case .checking:
            ProgressView()
                .controlSize(.small)
        case .resolved(.upToDate):
            Text("Up to Date")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        case .resolved(.updateAvailable):
            Text("Update Available")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)
        case .failed:
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    var updateResultRow: some View {
        switch updateVM.state {
        case .idle:
            EmptyView()
        case .checking:
            Text("Checking Releases…")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .resolved(let comparison):
            resolvedReleaseLink(comparison)
        case .failed:
            Link(destination: SwiftPiliProjectLinks.releasesURL) {
                HStack(spacing: 10) {
                    Text("Unable to check releases right now.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    func resolvedReleaseLink(_ comparison: AboutUpdateComparison) -> some View {
        let release: RemoteAppRelease
        let isNewer: Bool
        switch comparison {
        case .upToDate(let item):
            release = item
            isNewer = false
        case .updateAvailable(let item):
            release = item
            isNewer = true
        }

        return Link(destination: release.htmlURL) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Latest Release: \(release.displayTitle)")
                        .font(.subheadline.weight(isNewer ? .semibold : .regular))
                        .foregroundStyle(isNewer ? Color.accentColor : .primary)
                    if let publishedAt = release.publishedAt {
                        Text(publishedAt, format: .dateTime.year().month().day().hour().minute())
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if isNewer {
                    Text("Open Release Download")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
                Image(systemName: "arrow.up.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    var copySourceButton: some View {
        Button {
            copySourceToClipboard()
        } label: {
            HStack(spacing: 12) {
                SettingsIcon(symbol: "doc.on.doc", tint: .teal)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Copy Sideload Source URL")
                        .foregroundStyle(.primary)
                    Text(verbatim: "altsource.json")
                        .font(.caption)
                        .monospaced()
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if didCopySourceURL {
                    Text("Copied")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    func sideloadInstallerRow(_ installer: SideloadInstallerTarget) -> some View {
        Button {
            openInstallerOrCopyFallback(installer)
        } label: {
            HStack(spacing: 12) {
                SettingsIcon(symbol: installer.symbol, tint: .purple)
                installerTitleText(installer)
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: "arrow.up.forward.app")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    func installerTitleText(_ installer: SideloadInstallerTarget) -> some View {
        switch installer {
        case .sideStore:
            Text("Add to SideStore")
        case .altStore:
            Text("Add to AltStore")
        case .feather:
            Text("Add to Feather")
        }
    }

    var versionSection: some View {
        Section("Version") {
            valueRow("Version", value: info.version)
            valueRow("Build", value: info.build)
            LabeledContent("Commit") {
                if let commit = info.gitCommit {
                    HStack(spacing: 6) {
                        Text(verbatim: commit)
                            .monospaced()
                            .textSelection(.enabled)
                        if info.gitDirty == true {
                            Text("Modified")
                        }
                    }
                } else {
                    Text("Unknown")
                }
            }
            LabeledContent("Build Date") {
                if let date = info.buildDate {
                    Text(date, format: .dateTime.year().month().day().hour().minute())
                        .textSelection(.enabled)
                } else {
                    Text("Unknown")
                }
            }
        }
    }

    var acknowledgmentsSection: some View {
        Section {
            ForEach(SwiftPiliProjectLinks.openSourceCredits) { item in
                Link(destination: item.url) {
                    creditRow(item)
                }
            }
        } header: {
            Text("Acknowledgments")
        } footer: {
            Text("Made by haikiseven. SwiftPili is a native BiliBili client inspired by PiliPlus.")
        }
        .tint(.primary)
    }

    func creditRow(_ item: OpenSourceCreditItem) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.name)
                    .font(.body)
                    .foregroundStyle(.primary)
                Text(LocalizedStringKey(item.roleKey))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "arrow.up.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }

    func externalLinkRow(
        title: LocalizedStringKey,
        subtitle: String?,
        symbol: String,
        tint: Color
    ) -> some View {
        HStack(spacing: 12) {
            SettingsIcon(symbol: symbol, tint: tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(.primary)
                if let subtitle {
                    Text(verbatim: subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Image(systemName: "arrow.up.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }

    func valueRow(_ title: LocalizedStringKey, value: String?) -> some View {
        LabeledContent(title) {
            if let value {
                Text(verbatim: value)
                    .textSelection(.enabled)
            } else {
                Text("Unknown")
            }
        }
    }

    func copySourceToClipboard() {
        UIPasteboard.general.string = SwiftPiliProjectLinks.altSourceURLString
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        didCopySourceURL = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            didCopySourceURL = false
        }
    }

    func openInstallerOrCopyFallback(_ installer: SideloadInstallerTarget) {
        guard let url = installer.deepLinkURL() else {
            copySourceToClipboard()
            return
        }
        UIApplication.shared.open(url, options: [:]) { opened in
            if !opened {
                Task { @MainActor in
                    copySourceToClipboard()
                    showInstallerFallbackAlert = true
                }
            }
        }
    }
}

import SwiftUI
import UniformTypeIdentifiers

struct SettingsBackupFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct SettingsBackupView: View {
    @State private var exportDocument: SettingsBackupFileDocument?
    @State private var isExporting = false
    @State private var isImporting = false
    @State private var pendingBackup: AppConfigurationBackupDocument?
    @State private var pendingPreview: AppConfigurationBackupPreview?
    @State private var statusBanner: (text: String, isError: Bool)?

    private static let exportFilenameFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    var body: some View {
        List {
            Group {
                backupActionsSection
                coverageSection
                if let statusBanner {
                    statusSection(statusBanner)
                }
            }
            .listRowBackground(AppFill.card)
        }
        .readableFormWidth(.ambientBrowse)
        .accentContentBoundary()
        .navigationTitle("Settings Backup & Restore")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(
            isPresented: $isExporting,
            document: exportDocument,
            contentType: .json,
            defaultFilename: "SwiftPili-Settings-\(Self.exportFilenameFormatter.string(from: .now))"
        ) { result in
            switch result {
            case .success:
                statusBanner = (String(localized: "Backup exported successfully."), false)
            case .failure(let error):
                statusBanner = (error.localizedDescription, true)
            }
        }
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: [.json]
        ) { result in
            handlePickedImportFile(result)
        }
        .sheet(isPresented: Binding(
            get: { pendingBackup != nil && pendingPreview != nil },
            set: { if !$0 { pendingBackup = nil; pendingPreview = nil } }
        )) {
            if let backup = pendingBackup, let preview = pendingPreview {
                importPreviewSheet(backup: backup, preview: preview)
            }
        }
    }

    private var backupActionsSection: some View {
        Section {
            Button {
                prepareExport()
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Export Settings Backup")
                            .foregroundStyle(.primary)
                        Text("Save preferences and filter rules as a single JSON file")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    SettingsIcon(symbol: "square.and.arrow.up", tint: .blue)
                }
            }
            .buttonStyle(.plain)

            Button {
                isImporting = true
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Import Settings Backup")
                            .foregroundStyle(.primary)
                        Text("Overwrite all settings or merge filter rules only")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    SettingsIcon(symbol: "square.and.arrow.down", tint: .green)
                }
            }
            .buttonStyle(.plain)
        } header: {
            Text("Backup & Restore")
        } footer: {
            Text("Credentials, login cookies, and private account IDs are never included in backups.")
        }
    }

    private var coverageSection: some View {
        Section("Included Categories") {
            coverageRow("Appearance, Layout & Theme", symbol: "paintbrush.fill", tint: .indigo)
            coverageRow("Playback, Quality & Codec", symbol: "play.circle.fill", tint: .blue)
            coverageRow("Danmaku, Subtitles & SponsorBlock", symbol: "captions.bubble.fill", tint: .purple)
            coverageRow("Equalizer, Video Enhancement & Haptics", symbol: "sparkles.tv.fill", tint: .orange)
            coverageRow("CDN, Multi-Connection & Cache Limits", symbol: "network", tint: .teal)
            coverageRow("Local Blocklists & AI Comment Filter", symbol: "shield.lefthalf.filled", tint: .red)
        }
    }

    private func coverageRow(_ title: LocalizedStringKey, symbol: String, tint: Color) -> some View {
        Label {
            Text(title)
                .font(.subheadline)
        } icon: {
            SettingsIcon(symbol: symbol, tint: tint)
        }
    }

    private func statusSection(_ banner: (text: String, isError: Bool)) -> some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: banner.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(banner.isError ? .red : .green)
                Text(banner.text)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
            }
        }
    }

    private func importPreviewSheet(
        backup: AppConfigurationBackupDocument,
        preview: AppConfigurationBackupPreview
    ) -> some View {
        NavigationStack {
            List {
                Section("Backup Summary") {
                    LabeledContent("Exported At") {
                        Text(preview.exportedAt, format: .dateTime.year().month().day().hour().minute())
                    }
                    if let version = preview.appVersion {
                        LabeledContent("App Version", value: version)
                    }
                    LabeledContent("Preference Entries", value: "\(preview.preferenceCount)")
                    LabeledContent("Local Filter Rules", value: "\(preview.localFilterRuleCount)")
                    LabeledContent("Danmaku Filter Rules", value: "\(preview.danmakuRuleCount)")
                }

                Section {
                    Button {
                        applyImport(backup, mode: .overwriteAll)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Overwrite All Settings")
                                .fontWeight(.semibold)
                                .foregroundStyle(.biliAccent)
                            Text("Replace all preferences and filter rules with this backup")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button {
                        applyImport(backup, mode: .mergeRulesOnly)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Merge Filter Rules Only")
                                .fontWeight(.semibold)
                                .foregroundStyle(.primary)
                            Text("Keep current app settings and merge blocklists & danmaku rules")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Import Mode")
                }
            }
            .navigationTitle("Restore Backup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        pendingBackup = nil
                        pendingPreview = nil
                    }
                }
            }
        }
        .appStandardSheetSurface()
        .appAdaptiveSheet(compactDetents: [.medium, .large], padSizing: .form)
    }

    private func prepareExport() {
        do {
            let data = try AppConfigurationBackupStore.exportJSONData()
            exportDocument = SettingsBackupFileDocument(data: data)
            isExporting = true
            statusBanner = nil
        } catch {
            statusBanner = (error.localizedDescription, true)
        }
    }

    private func handlePickedImportFile(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let error):
            statusBanner = (error.localizedDescription, true)
        case .success(let url):
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let decoded = try AppConfigurationBackupStore.decodeBackup(from: data)
                pendingBackup = decoded
                pendingPreview = AppConfigurationBackupStore.preview(for: decoded)
                statusBanner = nil
            } catch {
                statusBanner = (error.localizedDescription, true)
            }
        }
    }

    private func applyImport(
        _ backup: AppConfigurationBackupDocument,
        mode: AppConfigurationImportMode
    ) {
        pendingBackup = nil
        pendingPreview = nil
        do {
            let result = try AppConfigurationBackupStore.importBackup(backup, mode: mode)
            switch result.mode {
            case .overwriteAll:
                statusBanner = (
                    String(
                        format: String(localized: "Restored %lld settings from backup."),
                        result.restoredPreferencesCount
                    ),
                    false
                )
            case .mergeRulesOnly:
                let totalMerged = result.mergedDanmakuRulesCount
                    + (result.localFilterSummary?.totalAdded ?? 0)
                statusBanner = (
                    String(
                        format: String(localized: "Merged %lld new filter rules."),
                        totalMerged
                    ),
                    false
                )
            }
        } catch {
            statusBanner = (error.localizedDescription, true)
        }
    }
}

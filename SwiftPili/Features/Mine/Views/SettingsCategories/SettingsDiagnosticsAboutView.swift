import SwiftUI

struct SettingsDiagnosticsAboutView: View {
    private let experiments = ExperimentalSettingsStore.shared

    @AppStorage("debug_logging_enabled") private var debugLogging = false
    @State private var showSetupWizard = false

    var body: some View {
        List {
            Group {
                diagnosticsSection
                experimentsAndSetupSection
                aboutSection
            }
            .listRowBackground(AppFill.card)
        }
        .readableFormWidth(.ambientBrowse)
        .accentContentBoundary()
        .navigationTitle(SettingsCategory.diagnosticsAbout.titleKey)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showSetupWizard) {
            SetupWizardView()
        }
    }

    private func canMutate(_ access: ExperimentalAccessReceipt?) -> Bool {
        guard let access else { return false }
        return experiments.storageError == nil && experiments.isCurrentAccess(access)
    }
}

private extension SettingsDiagnosticsAboutView {
    var diagnosticsSection: some View {
        let access = experiments.captureAccess(.diagnostics)
        let isMutable = canMutate(access)

        return Section("Diagnostics") {
            NavigationLink {
                HangReportView()
            } label: {
                settingsLabel("View App Reports", symbol: "exclamationmark.triangle")
            }

            Toggle(isOn: Binding(
                get: { debugLogging },
                set: { newValue in
                    guard canMutate(access) else { return }
                    debugLogging = newValue
                    _ = experiments.setDebugLoggingEnabled(newValue)
                }
            )) {
                settingsLabel("Debug Logging", symbol: "waveform.path.ecg")
            }
            .disabled(!isMutable)
        }
    }

    var experimentsAndSetupSection: some View {
        Section("Experiments & Setup") {
            NavigationLink {
                ExperimentalSettingsView()
            } label: {
                LabeledContent {
                    Text(experiments.snapshot.masterEnabled ? "On" : "Off")
                } label: {
                    settingsLabel("Experimental Features", symbol: "flask")
                }
            }

            Button {
                showSetupWizard = true
            } label: {
                settingsLabel("Setup Wizard", symbol: "wand.and.stars")
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            NavigationLink {
                SettingsBackupView()
            } label: {
                settingsLabel("Settings Backup & Restore", symbol: "arrow.up.arrow.down.circle")
            }
        }
    }

    var aboutSection: some View {
        Section("About") {
            NavigationLink {
                AboutView()
            } label: {
                LabeledContent {
                    if let version = AppBuildInfo.current.version {
                        Text(verbatim: version)
                            .monospacedDigit()
                    }
                } label: {
                    settingsLabel("About", symbol: "info.circle")
                }
            }
        }
    }

    func settingsLabel(_ title: LocalizedStringKey, symbol: String) -> some View {
        Label {
            Text(title)
        } icon: {
            SettingsIcon(symbol: symbol)
        }
    }
}

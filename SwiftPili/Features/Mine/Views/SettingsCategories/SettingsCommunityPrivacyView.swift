import SwiftUI

struct SettingsCommunityPrivacyView: View {
    private let experiments = ExperimentalSettingsStore.shared

    @AppStorage("show_comment_ornaments") private var showCommentOrnaments = false
    @AppStorage(ClipboardLinkDetector.settingsKey) private var clipboardLinkDetection = false

    var body: some View {
        List {
            Group {
                contentFilterSection
                commentsSection
                privacySection
            }
            .listRowBackground(AppFill.card)
        }
        .readableFormWidth(.ambientBrowse)
        .accentContentBoundary()
        .navigationTitle(SettingsCategory.communityPrivacy.titleKey)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private extension SettingsCommunityPrivacyView {
    var contentFilterSection: some View {
        Section("Content Filtering") {
            NavigationLink {
                LocalContentFilterSettingsView()
            } label: {
                let filterStore = LocalContentFilterStore.shared
                LabeledContent {
                    if !filterStore.isEnabled {
                        Text("Off")
                    } else if filterStore.activeRuleCount > 0 {
                        Text(verbatim: "\(filterStore.activeRuleCount)")
                            .monospacedDigit()
                    } else {
                        Text("On")
                    }
                } label: {
                    settingsLabel("Local Content Filter", symbol: "line.3.horizontal.decrease.circle")
                }
            }

            NavigationLink {
                CommentAIFilterSettingsView()
            } label: {
                LabeledContent {
                    Text(aiCommentFilterSummary)
                } label: {
                    settingsLabel("AI Comment Filter", symbol: "sparkle.magnifyingglass")
                }
            }
        }
    }

    var commentsSection: some View {
        Section("Comments & Community") {
            Toggle(isOn: Binding(
                get: { experiments.autoVerifyEnabled },
                set: { _ = experiments.setAutoVerifyEnabled($0) }
            )) {
                settingsLabel("Verify Posted Comments", symbol: "text.badge.checkmark")
            }
            .disabled(experiments.storageError != nil)

            if let commentToolsAccess = experiments.captureAccess(.commentTools) {
                NavigationLink {
                    CommentCheckView(access: commentToolsAccess)
                } label: {
                    settingsLabel("Comment Check", symbol: "eye.trianglebadge.exclamationmark")
                }
            }

            Toggle(isOn: $showCommentOrnaments) {
                settingsLabel("Show Comment Ornaments", symbol: "sparkles")
            }
        }
    }

    var privacySection: some View {
        Section("Privacy & Safety") {
            Toggle(isOn: Binding(
                get: { BlocklistManager.shared.isEnabled },
                set: { BlocklistManager.shared.isEnabled = $0 }
            )) {
                settingsLabel("Enable Blocking", symbol: "hand.raised")
            }

            NavigationLink {
                BlacklistView()
            } label: {
                let blockedCount = BlocklistManager.shared.blockedMids.count
                LabeledContent {
                    if blockedCount > 0 {
                        Text(verbatim: "\(blockedCount)")
                            .monospacedDigit()
                    }
                } label: {
                    settingsLabel("Blocked Users", symbol: "person.crop.circle.badge.xmark")
                }
            }

            Toggle(isOn: $clipboardLinkDetection) {
                settingsLabel("Clipboard Link Detection", symbol: "doc.on.clipboard")
            }

            Toggle(isOn: Binding(
                get: { HistoryPrivacyStore.shared.isPaused },
                set: { newValue in
                    Task {
                        let applied = await HistoryPrivacyStore.shared.setPaused(newValue)
                        if applied, newValue {
                            await SpotlightIndexManager.shared.clearDomain(.history)
                        }
                    }
                }
            )) {
                settingsLabel("Pause Watch History", symbol: "eye.slash")
            }
            .disabled(HistoryPrivacyStore.shared.isUpdating)
            .task {
                await HistoryPrivacyStore.shared.syncFromCloud()
            }

            Toggle(isOn: Binding(
                get: { SpotlightIndexManager.shared.isEnabled },
                set: { SpotlightIndexManager.shared.isEnabled = $0 }
            )) {
                settingsLabel("Spotlight Indexing", symbol: "magnifyingglass.circle")
            }

            Button(role: .destructive) {
                Task {
                    await SpotlightIndexManager.shared.clearAllIndexes()
                    AppNoticeCenter.shared.show(
                        String(localized: "Spotlight index cleared"),
                        style: .success
                    )
                }
            } label: {
                settingsLabel("Clear Spotlight Index", symbol: "trash")
            }
        }
    }

    var aiCommentFilterSummary: String {
        guard experiments.isAllowed(.aiCommentFilter) else {
            return String(localized: "Off")
        }
        let config = experiments.commentAIFilter
        if config.rules.customThresholdOverride != nil {
            return "\(config.mode.localizedTitle) \(config.effectiveThreshold)%"
        }
        return config.sensitivity.localizedTitle
    }

    func settingsLabel(_ title: LocalizedStringKey, symbol: String) -> some View {
        Label {
            Text(title)
        } icon: {
            SettingsIcon(symbol: symbol)
        }
    }
}

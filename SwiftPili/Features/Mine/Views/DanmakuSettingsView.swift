import Combine
import SwiftUI
import UIKit

enum DanmakuAreaPreset: CaseIterable, Identifiable, Sendable {
    case quarter
    case half
    case threeQuarters
    case full

    var id: Self { self }

    var fraction: Double {
        switch self {
        case .quarter: 0.25
        case .half: 0.50
        case .threeQuarters: 0.75
        case .full: 1.00
        }
    }

    var titleKey: LocalizedStringKey {
        switch self {
        case .quarter: "1/4 Screen"
        case .half: "Half Screen"
        case .threeQuarters: "3/4 Screen"
        case .full: "Full Screen Area"
        }
    }

    static func matching(_ rawArea: Double) -> Self? {
        let effective = DanmakuRenderPreferences.effectiveDisplayArea(rawArea)
        return allCases.first { abs($0.fraction - effective) < 0.03 }
    }
}

enum DanmakuSpeedPreset: CaseIterable, Identifiable, Sendable {
    case verySlow
    case slow
    case standard
    case fast
    case veryFast

    var id: Self { self }

    var scrollLifetime: Double {
        switch self {
        case .verySlow: 15.0
        case .slow: 12.0
        case .standard: DanmakuRenderPreferences.defaultScrollLifetime
        case .fast: 6.5
        case .veryFast: 4.0
        }
    }

    var titleKey: LocalizedStringKey {
        switch self {
        case .verySlow: "DanmakuSpeedVerySlow"
        case .slow: "DanmakuSpeedSlow"
        case .standard: "DanmakuSpeedStandard"
        case .fast: "DanmakuSpeedFast"
        case .veryFast: "DanmakuSpeedVeryFast"
        }
    }

    static func nearest(for lifetime: Double) -> Self {
        let clamped = min(
            DanmakuRenderPreferences.scrollLifetimeRange.upperBound,
            max(DanmakuRenderPreferences.scrollLifetimeRange.lowerBound, lifetime)
        )
        return allCases.min {
            abs($0.scrollLifetime - clamped) < abs($1.scrollLifetime - clamped)
        } ?? .standard
    }
}

enum CloudDanmakuFilterValidationError: Error, Equatable, Sendable {
    case empty
    case invalidRegex(String)
    case duplicate
}

enum CloudDanmakuFilterValidation: Sendable {
    static func validate(
        pattern: String,
        kind: CloudDanmakuFilterRule.RuleKind,
        existingRules: [CloudDanmakuFilterRule]
    ) -> Result<String, CloudDanmakuFilterValidationError> {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.empty) }
        if kind == .regex {
            do {
                _ = try NSRegularExpression(pattern: trimmed)
            } catch {
                return .failure(.invalidRegex(error.localizedDescription))
            }
        }
        let isDuplicate = existingRules.contains { existing in
            guard existing.type == kind.rawValue else { return false }
            let existingTrimmed = existing.filter.trimmingCharacters(in: .whitespacesAndNewlines)
            if kind == .regex {
                return existingTrimmed == trimmed
            }
            return existingTrimmed.caseInsensitiveCompare(trimmed) == .orderedSame
        }
        if isDuplicate {
            return .failure(.duplicate)
        }
        return .success(trimmed)
    }
}

struct DanmakuSettingsView: View {
    @AppStorage(DanmakuFeatureGate.defaultsKey) private var enabled = false
    @AppStorage(DanmakuRenderPreferences.opacityKey)
    private var opacity = DanmakuRenderPreferences.defaultOpacity
    @AppStorage(DanmakuRenderPreferences.fontScaleKey)
    private var fontScale = DanmakuRenderPreferences.defaultFontScale
    @AppStorage(DanmakuRenderPreferences.fullscreenFontScaleKey)
    private var storedFullscreenFontScale: Double?
    @AppStorage(DanmakuRenderPreferences.scrollLifetimeKey)
    private var scrollLifetime = DanmakuRenderPreferences.defaultScrollLifetime
    @AppStorage(DanmakuRenderPreferences.displayAreaKey)
    private var displayArea = DanmakuRenderPreferences.defaultDisplayArea
    @AppStorage(DanmakuRenderPreferences.showScrollKey) private var showScroll = true
    @AppStorage(DanmakuRenderPreferences.showTopKey) private var showTop = true
    @AppStorage(DanmakuRenderPreferences.showBottomKey) private var showBottom = true
    @AppStorage(DanmakuRenderPreferences.avoidOverlapKey)
    private var avoidsOverlap = DanmakuRenderPreferences.defaultAvoidOverlap
    @AppStorage(DanmakuRenderPreferences.smartMaskKey)
    private var smartMask = DanmakuRenderPreferences.defaultSmartMask
    @State private var keywordDraft = ""
    @State private var keywords = DanmakuRenderPreferences.load().blockedKeywords
    @State private var blockedSenders = DanmakuRenderPreferences.load().blockedSenderHashes
    @State private var showClearBlockedSendersConfirm = false
    @State private var cloudRules: [CloudDanmakuFilterRule] = []
    @State private var isLoadingCloudRules = false
    @State private var hasLoadedCloudRules = false
    @State private var cloudLoadError: String?
    @State private var deletingCloudRuleIDs: Set<Int> = []
    @State private var showAddCloudRuleSheet = false

    private var cloudLoadKey: String {
        "\(enabled)-\(AuthManager.shared.isLoggedIn)"
    }

    var body: some View {
        List {
            Group {
                masterSection
                if enabled {
                    appearanceSection
                    filterSection
                    blockedSendersSection
                    cloudFiltersSection
                }
            }
            .listRowBackground(AppFill.card)
        }
        .refreshable {
            if enabled, AuthManager.shared.isLoggedIn {
                await loadCloudFilters(force: true)
            }
        }
        .readableFormWidth()
        .accentContentBoundary()
        .navigationTitle("Danmaku")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reloadFilterLists)
        .task(id: cloudLoadKey) {
            if enabled, AuthManager.shared.isLoggedIn {
                if !hasLoadedCloudRules {
                    await loadCloudFilters(force: false)
                }
            } else if !AuthManager.shared.isLoggedIn {
                cloudRules = []
                hasLoadedCloudRules = false
                cloudLoadError = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .danmakuPreferencesCommit)) { _ in
            reloadFilterLists()
        }
        .confirmationDialog(
            "Clear all blocked danmaku senders?",
            isPresented: $showClearBlockedSendersConfirm,
            titleVisibility: .visible
        ) {
            Button("Clear All", role: .destructive, action: clearBlockedSenders)
        }
        .sheet(isPresented: $showAddCloudRuleSheet) {
            CloudDanmakuRuleAddSheet(existingRules: cloudRules) { addedKind, addedPattern in
                handleCloudRuleAdded(kind: addedKind, pattern: addedPattern)
            }
        }
    }

    private var masterSection: some View {
        Section {
            Toggle(isOn: $enabled) {
                Label {
                    Text("Show Danmaku")
                } icon: {
                    SettingsIcon(symbol: "bubble.left.and.text.bubble.right")
                }
            }
        }
    }

    private var appearanceSection: some View {
        Section("Display") {
            DanmakuTypeSelectorRow(
                showScroll: $showScroll,
                showTop: $showTop,
                showBottom: $showBottom,
                surface: .settings
            )
            DanmakuAreaSelectorRow(
                displayArea: $displayArea,
                surface: .settings
            )
            DanmakuSpeedSelectorRow(
                scrollLifetime: $scrollLifetime,
                surface: .settings
            )
            DanmakuValueStepperRow(
                title: "Opacity",
                accessibilityTitle: String(localized: "Opacity"),
                symbol: "circle.lefthalf.filled",
                valueLabel: danmakuPercent(opacity),
                value: $opacity,
                range: DanmakuRenderPreferences.opacityRange,
                step: 0.05,
                surface: .settings
            )
            DanmakuValueStepperRow(
                title: "Font Size",
                accessibilityTitle: String(localized: "Font Size"),
                symbol: "textformat.size",
                valueLabel: danmakuPercent(fontScale),
                value: inlineFontScale,
                range: DanmakuRenderPreferences.fontScaleRange,
                step: 0.1,
                surface: .settings
            )
            DanmakuValueStepperRow(
                title: "Fullscreen Font Size",
                accessibilityTitle: String(localized: "Fullscreen Font Size"),
                symbol: "arrow.up.left.and.arrow.down.right",
                valueLabel: danmakuPercent(fullscreenFontScale.wrappedValue),
                value: fullscreenFontScale,
                range: DanmakuRenderPreferences.fontScaleRange,
                step: 0.1,
                surface: .settings
            )
            Toggle(isOn: $smartMask) {
                Label {
                    Text("Smart Anti-Occlusion")
                } icon: {
                    SettingsIcon(symbol: "person.crop.rectangle")
                }
            }
            Toggle(isOn: $avoidsOverlap) {
                Label {
                    Text("Keep Subtitles Clear")
                } icon: {
                    SettingsIcon(symbol: "captions.bubble")
                }
            }
        }
    }

    private var filterSection: some View {
        Section("Blocked Keywords") {
            HStack {
                TextField("Blocked Keywords", text: $keywordDraft)
                    .textInputAutocapitalization(.never)
                    .submitLabel(.done)
                    .onSubmit(addKeyword)
                Button("Add", action: addKeyword)
                    .disabled(keywordDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            ForEach(keywords, id: \.self) { keyword in
                Text(verbatim: keyword)
            }
            .onDelete(perform: deleteKeywords)
        }
    }

    private var blockedSendersSection: some View {
        Section {
            if blockedSenders.isEmpty {
                Text("Tap any danmaku in the player to block its sender.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                blockedSendersGrid
            }
        } header: {
            blockedSendersHeader
        }
    }

    private var blockedSendersHeader: some View {
        HStack {
            Text("Blocked Senders")
            if !blockedSenders.isEmpty {
                Text(verbatim: "(\(blockedSenders.count))")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !blockedSenders.isEmpty {
                Button("Clear All", role: .destructive) {
                    showClearBlockedSendersConfirm = true
                }
                .font(.caption.weight(.medium))
                .textCase(nil)
            }
        }
    }

    private var blockedSendersGrid: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 118), spacing: 8)],
            alignment: .leading,
            spacing: 8
        ) {
            ForEach(blockedSenders, id: \.self) { hash in
                blockedSenderChip(hash)
            }
        }
        .padding(.vertical, 4)
    }

    private func blockedSenderChip(_ hash: String) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: hash)
                .font(.caption.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 2)
            Button {
                removeBlockedSender(hash)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Unblock sender"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(AppFill.inset, in: Capsule())
    }

    private var cloudFiltersSection: some View {
        Group {
            if !AuthManager.shared.isLoggedIn {
                Section("Cloud Danmaku Filters") {
                    Label {
                        Text("Sign in to sync and manage your Bilibili cloud danmaku filters.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } icon: {
                        SettingsIcon(symbol: "icloud")
                    }
                }
            } else {
                Section {
                    Button {
                        showAddCloudRuleSheet = true
                    } label: {
                        Label("Add Cloud Filter Rule", systemImage: "plus.circle")
                            .foregroundStyle(Color.biliAccent)
                    }

                    if isLoadingCloudRules && !hasLoadedCloudRules {
                        HStack {
                            Spacer()
                            ProgressView()
                            Spacer()
                        }
                        .padding(.vertical, 8)
                    } else if let cloudLoadError, cloudRules.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(verbatim: cloudLoadError)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Button("Retry") {
                                Task { await loadCloudFilters(force: true) }
                            }
                            .font(.subheadline.weight(.medium))
                        }
                        .padding(.vertical, 4)
                    } else if hasLoadedCloudRules && cloudRules.isEmpty {
                        Text("No Cloud Filter Rules")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(cloudRules) { rule in
                            cloudFilterRow(rule)
                        }
                        .onDelete(perform: deleteCloudRules)
                    }
                } header: {
                    cloudFiltersHeader
                }
            }
        }
    }

    private var cloudFiltersHeader: some View {
        HStack {
            Text("Cloud Danmaku Filters")
            if !cloudRules.isEmpty {
                Text(verbatim: "(\(cloudRules.count))")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isLoadingCloudRules {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button {
                    Task { await loadCloudFilters(force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.medium))
                }
                .textCase(nil)
                .accessibilityLabel(Text("Refresh Cloud Filters"))
            }
        }
    }

    private func cloudFilterRow(_ rule: CloudDanmakuFilterRule) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    cloudRuleKindBadge(rule)
                    Text(verbatim: rule.filter)
                        .font(rule.isRegex || rule.kind == .userHash ? .body.monospaced() : .body)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                }
                if let comment = rule.comment?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !comment.isEmpty {
                    Text(verbatim: comment)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if deletingCloudRuleIDs.contains(rule.id) {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }

    private func cloudRuleKindBadge(_ rule: CloudDanmakuFilterRule) -> some View {
        let spec: (LocalizedStringKey, Color) = switch rule.kind {
        case .keyword: ("Keyword", .blue)
        case .regex: ("Regex", .purple)
        case .userHash: ("User", .orange)
        case nil: ("Other", .secondary)
        }
        return Text(spec.0)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(spec.1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(spec.1.opacity(0.12), in: Capsule())
    }

    private func loadCloudFilters(force: Bool) async {
        guard AuthManager.shared.isLoggedIn else { return }
        if isLoadingCloudRules && !force { return }
        isLoadingCloudRules = true
        cloudLoadError = nil
        defer { isLoadingCloudRules = false }
        do {
            cloudRules = try await DanmakuAPI.getUserFilters()
            hasLoadedCloudRules = true
        } catch {
            if !Task.isCancelled, !BiliAPIRetryPolicy.isCancellation(error) {
                cloudLoadError = error.localizedDescription
                PlayerLog.log("[DanmakuSettings] load cloud filters failed: \(error)")
            }
        }
    }

    private func deleteCloudRules(at offsets: IndexSet) {
        let targets = offsets.compactMap { index -> CloudDanmakuFilterRule? in
            cloudRules.indices.contains(index) ? cloudRules[index] : nil
        }.filter { $0.id > 0 && !deletingCloudRuleIDs.contains($0.id) }
        guard !targets.isEmpty else { return }

        let targetIDs = Set(targets.map(\.id))
        let previousRules = cloudRules
        cloudRules.removeAll { targetIDs.contains($0.id) }
        deletingCloudRuleIDs.formUnion(targetIDs)

        Task {
            defer { deletingCloudRuleIDs.subtract(targetIDs) }
            var failedIDs: Set<Int> = []
            var hadNonCancellationFailure = false
            for rule in targets {
                do {
                    try await DanmakuAPI.deleteUserFilter(id: rule.id)
                } catch {
                    failedIDs.insert(rule.id)
                    if !Task.isCancelled, !BiliAPIRetryPolicy.isCancellation(error) {
                        hadNonCancellationFailure = true
                        PlayerLog.log("[DanmakuSettings] delete cloud filter \(rule.id) failed: \(error)")
                    }
                }
            }

            if failedIDs.isEmpty {
                NotificationCenter.default.post(name: .danmakuPreferencesCommit, object: nil)
                reloadFilterLists()
                AppNoticeCenter.shared.show(
                    String(localized: "Cloud filter rule deleted"),
                    style: .success
                )
            } else {
                let deletedIDs = targetIDs.subtracting(failedIDs)
                cloudRules = previousRules.filter { !deletedIDs.contains($0.id) }
                if !deletedIDs.isEmpty {
                    NotificationCenter.default.post(name: .danmakuPreferencesCommit, object: nil)
                    reloadFilterLists()
                }
                if hadNonCancellationFailure {
                    AppNoticeCenter.shared.showError(
                        String(localized: "Failed to delete cloud filter rule")
                    )
                }
            }
        }
    }

    private func handleCloudRuleAdded(
        kind: CloudDanmakuFilterRule.RuleKind,
        pattern: String
    ) {
        if kind == .keyword {
            DanmakuRenderPreferences.addBlockedKeyword(pattern)
            DanmakuTapCoordinator.shared.pruneMatchingKeyword(pattern)
        } else {
            NotificationCenter.default.post(name: .danmakuPreferencesCommit, object: nil)
        }
        reloadFilterLists()
        AppNoticeCenter.shared.show(
            String(localized: "Cloud filter rule added"),
            style: .success
        )
        Task {
            await loadCloudFilters(force: true)
        }
    }

    private func reloadFilterLists() {
        let prefs = DanmakuRenderPreferences.load()
        keywords = prefs.blockedKeywords
        blockedSenders = prefs.blockedSenderHashes
    }

    private func addKeyword() {
        let text = keywordDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        keywordDraft = ""
        DanmakuRenderPreferences.addBlockedKeyword(text)
        DanmakuTapCoordinator.shared.pruneMatchingKeyword(text)
        keywords = DanmakuRenderPreferences.load().blockedKeywords
    }

    private func deleteKeywords(at offsets: IndexSet) {
        keywords.remove(atOffsets: offsets)
        UserDefaults.standard.set(keywords, forKey: DanmakuRenderPreferences.blockKeywordsKey)
        NotificationCenter.default.post(name: .danmakuPreferencesCommit, object: nil)
    }

    private func removeBlockedSender(_ hash: String) {
        DanmakuRenderPreferences.removeBlockedSenderHash(hash)
        blockedSenders = DanmakuRenderPreferences.load().blockedSenderHashes
    }

    private func clearBlockedSenders() {
        DanmakuRenderPreferences.clearBlockedSenderHashes()
        blockedSenders = []
    }

    private var inlineFontScale: Binding<Double> {
        danmakuInlineFontScale(stored: fontScale)
    }

    private var fullscreenFontScale: Binding<Double> {
        danmakuFullscreenFontScale(stored: $storedFullscreenFontScale, inline: fontScale)
    }
}

private struct CloudDanmakuRuleAddSheet: View {
    let existingRules: [CloudDanmakuFilterRule]
    let onAdded: (CloudDanmakuFilterRule.RuleKind, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedKind: CloudDanmakuFilterRule.RuleKind = .keyword
    @State private var patternDraft = ""
    @State private var isSubmitting = false
    @State private var submitError: String?

    private var validationResult: Result<String, CloudDanmakuFilterValidationError> {
        CloudDanmakuFilterValidation.validate(
            pattern: patternDraft,
            kind: selectedKind,
            existingRules: existingRules
        )
    }

    private var canSubmit: Bool {
        guard !isSubmitting else { return false }
        if case .success = validationResult { return true }
        return false
    }

    private var inlineValidationMessage: String? {
        guard !patternDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        switch validationResult {
        case .success:
            return nil
        case .failure(.empty):
            return nil
        case .failure(.duplicate):
            return String(localized: "This cloud filter rule already exists.")
        case .failure(.invalidRegex(let reason)):
            return String(format: String(localized: "Invalid regular expression: %@"), reason)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Rule Type") {
                    Picker("Rule Type", selection: $selectedKind) {
                        Text("Keyword").tag(CloudDanmakuFilterRule.RuleKind.keyword)
                        Text("Regex").tag(CloudDanmakuFilterRule.RuleKind.regex)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                .listRowBackground(AppFill.card)

                Section {
                    TextField(
                        selectedKind == .regex
                            ? String(localized: "Regular expression pattern")
                            : String(localized: "Keyword to block"),
                        text: $patternDraft
                    )
                    .font(selectedKind == .regex ? .body.monospaced() : .body)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit {
                        if canSubmit { submit() }
                    }
                    .onChange(of: patternDraft) { _, _ in
                        submitError = nil
                    }
                    .onChange(of: selectedKind) { _, _ in
                        submitError = nil
                    }
                } footer: {
                    if let inlineValidationMessage {
                        Text(verbatim: inlineValidationMessage)
                            .foregroundStyle(.red)
                    } else if let submitError {
                        Text(verbatim: submitError)
                            .foregroundStyle(.red)
                    }
                }
                .listRowBackground(AppFill.card)
            }
            .navigationTitle("Add Cloud Filter Rule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isSubmitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSubmitting {
                        ProgressView()
                    } else {
                        Button("Add", action: submit)
                            .disabled(!canSubmit)
                    }
                }
            }
        }
        .appStandardSheetSurface()
        .appAdaptiveSheet(compactDetents: [.height(300), .medium], padSizing: .form)
    }

    private func submit() {
        guard case .success(let validPattern) = validationResult, !isSubmitting else { return }
        isSubmitting = true
        submitError = nil
        let targetKind = selectedKind
        Task {
            defer { isSubmitting = false }
            do {
                try await DanmakuAPI.addUserFilter(type: targetKind, filter: validPattern)
                onAdded(targetKind, validPattern)
                dismiss()
            } catch {
                if !Task.isCancelled, !BiliAPIRetryPolicy.isCancellation(error) {
                    submitError = error.localizedDescription
                    PlayerLog.log("[DanmakuSettings] add cloud filter failed: \(error)")
                }
            }
        }
    }
}

private func danmakuFullscreenFontScale(stored: Binding<Double?>, inline: Double) -> Binding<Double> {
    Binding(
        get: { stored.wrappedValue ?? inline },
        set: { stored.wrappedValue = $0 }
    )
}

private func danmakuInlineFontScale(stored: Double) -> Binding<Double> {
    Binding(
        get: { stored },
        set: { DanmakuRenderPreferences.setInlineFontScale($0) }
    )
}

private func danmakuPercent(_ value: Double) -> String {
    let whole = Int((value * 100).rounded())
    return "\(whole)%"
}

// MARK: - Player Sheet Wrapper (Inline & Portrait Fullscreen)

struct PlayerDanmakuSettingsSheet: View {
    let presentation: DanmakuPresentation
    let onClose: () -> Void

    var body: some View {
        DanmakuPlayerSettingsPanel(
            presentation: presentation,
            surface: .sheet,
            onClose: onClose
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(uiColor: .systemBackground))
        .accentContentBoundary()
        .appAdaptiveSheet(
            compactDetents: [PresentationDetent.height(352)],
            padSizing: .form,
            dragIndicator: .visible,
            interactiveUpThrough: .height(352)
        )
    }
}

// MARK: - In-Player Danmaku Settings Panel

struct DanmakuPlayerSettingsPanel: View {
    let presentation: DanmakuPresentation
    enum Surface { case overlay, sheet }
    var surface: Surface = .overlay
    let onClose: () -> Void

    @AppStorage(DanmakuRenderPreferences.opacityKey)
    private var opacity = DanmakuRenderPreferences.defaultOpacity
    @AppStorage(DanmakuRenderPreferences.fontScaleKey)
    private var fontScale = DanmakuRenderPreferences.defaultFontScale
    @AppStorage(DanmakuRenderPreferences.fullscreenFontScaleKey)
    private var storedFullscreenFontScale: Double?
    @AppStorage(DanmakuRenderPreferences.scrollLifetimeKey)
    private var scrollLifetime = DanmakuRenderPreferences.defaultScrollLifetime
    @AppStorage(DanmakuRenderPreferences.displayAreaKey)
    private var displayArea = DanmakuRenderPreferences.defaultDisplayArea
    @AppStorage(DanmakuRenderPreferences.avoidOverlapKey)
    private var avoidsOverlap = DanmakuRenderPreferences.defaultAvoidOverlap
    @AppStorage(DanmakuRenderPreferences.smartMaskKey)
    private var smartMask = DanmakuRenderPreferences.defaultSmartMask
    @AppStorage(DanmakuRenderPreferences.showScrollKey) private var showScroll = true
    @AppStorage(DanmakuRenderPreferences.showTopKey) private var showTop = true
    @AppStorage(DanmakuRenderPreferences.showBottomKey) private var showBottom = true

    private var controlSurface: DanmakuControlSurface {
        surface == .overlay ? .overlay : .sheet
    }

    private var isDefaultConfiguration: Bool {
        abs(opacity - DanmakuRenderPreferences.defaultOpacity) < 0.005
            && abs(presentedFontScale.wrappedValue - DanmakuRenderPreferences.defaultFontScale) < 0.005
            && abs(scrollLifetime - DanmakuRenderPreferences.defaultScrollLifetime) < 0.05
            && abs(
                DanmakuRenderPreferences.effectiveDisplayArea(displayArea)
                    - DanmakuRenderPreferences.defaultDisplayArea
            ) < 0.005
            && smartMask == DanmakuRenderPreferences.defaultSmartMask
            && avoidsOverlap == DanmakuRenderPreferences.defaultAvoidOverlap
            && showScroll && showTop && showBottom
    }

    var body: some View {
        switch surface {
        case .overlay:
            let panelShape = RoundedRectangle(cornerRadius: AppRadius.panel, style: .continuous)
            let overlayContent = controls
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            ViewThatFits(in: .vertical) {
                overlayContent
                ScrollView {
                    overlayContent
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .frame(width: 336)
            .clipShape(panelShape)
            .appGlass(in: panelShape)
            .environment(\.colorScheme, .dark)
        case .sheet:
            let sheetContent = controls
                .padding(.horizontal, 18)
                .padding(.top, 18)
                .padding(.bottom, 14)
            ViewThatFits(in: .vertical) {
                sheetContent
                ScrollView {
                    sheetContent
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: surface == .overlay ? 9 : 12) {
            headerRow

            DanmakuTypeSelectorRow(
                showScroll: $showScroll,
                showTop: $showTop,
                showBottom: $showBottom,
                surface: controlSurface
            )

            protectionPillsRow

            DanmakuAreaSelectorRow(
                displayArea: $displayArea,
                surface: controlSurface
            )

            DanmakuSpeedSelectorRow(
                scrollLifetime: $scrollLifetime,
                surface: controlSurface
            )

            DanmakuValueStepperRow(
                title: "Opacity",
                accessibilityTitle: String(localized: "Opacity"),
                symbol: "circle.lefthalf.filled",
                valueLabel: danmakuPercent(opacity),
                value: $opacity,
                range: DanmakuRenderPreferences.opacityRange,
                step: 0.05,
                surface: controlSurface
            )

            DanmakuValueStepperRow(
                title: presentation == .fullscreen ? "Fullscreen Font Size" : "Font Size",
                accessibilityTitle: presentation == .fullscreen
                    ? String(localized: "Fullscreen Font Size")
                    : String(localized: "Font Size"),
                symbol: "textformat.size",
                valueLabel: danmakuPercent(presentedFontScale.wrappedValue),
                value: presentedFontScale,
                range: DanmakuRenderPreferences.fontScaleRange,
                step: 0.1,
                surface: controlSurface
            )
        }
        .font(.subheadline)
        .accentContentBoundary()
    }

    private var headerRow: some View {
        HStack(spacing: 10) {
            Text("Danmaku Settings")
                .font(surface == .overlay ? .subheadline.weight(.semibold) : .headline)
                .foregroundStyle(surface == .overlay ? Color.white : Color.primary)

            Spacer(minLength: 8)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                resetToDefaults()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.caption2.weight(.semibold))
                    Text("Reset")
                        .font(.caption.weight(.medium))
                }
                .foregroundStyle(
                    surface == .overlay
                        ? Color.white.opacity(isDefaultConfiguration ? 0.35 : 0.88)
                        : (isDefaultConfiguration ? Color.secondary.opacity(0.45) : Color.biliAccent)
                )
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    surface == .overlay ? Color.white.opacity(0.10) : AppFill.inset,
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .disabled(isDefaultConfiguration)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(surface == .overlay ? Color.white.opacity(0.85) : Color.secondary)
                    .frame(width: 28, height: 28)
                    .background(
                        surface == .overlay ? Color.white.opacity(0.12) : AppFill.inset,
                        in: Circle()
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Close"))
        }
    }

    private var protectionPillsRow: some View {
        HStack(spacing: 6) {
            DanmakuTogglePill(
                title: "Smart Anti-Occlusion",
                symbol: "person.crop.rectangle",
                isOn: $smartMask,
                equalWidth: true,
                surface: controlSurface
            )
            DanmakuTogglePill(
                title: "Keep Subtitles Clear",
                symbol: "captions.bubble",
                isOn: $avoidsOverlap,
                equalWidth: true,
                surface: controlSurface
            )
        }
    }

    private var presentedFontScale: Binding<Double> {
        switch presentation {
        case .inline: danmakuInlineFontScale(stored: fontScale)
        case .fullscreen:
            danmakuFullscreenFontScale(stored: $storedFullscreenFontScale, inline: fontScale)
        }
    }

    private func resetToDefaults() {
        opacity = DanmakuRenderPreferences.defaultOpacity
        switch presentation {
        case .inline:
            DanmakuRenderPreferences.setInlineFontScale(DanmakuRenderPreferences.defaultFontScale)
        case .fullscreen:
            storedFullscreenFontScale = DanmakuRenderPreferences.defaultFontScale
        }
        scrollLifetime = DanmakuRenderPreferences.defaultScrollLifetime
        displayArea = DanmakuRenderPreferences.defaultDisplayArea
        smartMask = DanmakuRenderPreferences.defaultSmartMask
        avoidsOverlap = DanmakuRenderPreferences.defaultAvoidOverlap
        showScroll = true
        showTop = true
        showBottom = true
    }
}

// MARK: - Shared Non-Hijacking Controls

private enum DanmakuControlSurface {
    case settings
    case overlay
    case sheet

    var compactRow: Bool { self != .settings }
}

private struct DanmakuTogglePill: View {
    let title: LocalizedStringKey
    let symbol: String
    @Binding var isOn: Bool
    var equalWidth = true
    let surface: DanmakuControlSurface

    var body: some View {
        let active = isOn
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            isOn.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: active ? "checkmark" : symbol)
                    .font(.caption2.weight(.semibold))
                    .frame(width: 12)
                Text(title)
                    .font(.caption.weight(active ? .semibold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .foregroundStyle(danmakuPillForeground(isOn: active, surface: surface))
            .padding(.horizontal, equalWidth ? 6 : 9)
            .padding(.vertical, surface == .overlay ? 5.5 : 7)
            .frame(maxWidth: equalWidth ? .infinity : nil)
            .background(danmakuPillBackground(isOn: active, surface: surface), in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(danmakuPillStroke(isOn: active, surface: surface), lineWidth: 0.8)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.borderless)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityValue(Text(active ? "On" : "Off"))
    }
}

private struct DanmakuChoiceSegmentRow<Option: Identifiable & Equatable>: View {
    let title: LocalizedStringKey
    let symbol: String
    let fallbackValueLabel: String?
    let options: [Option]
    let selected: Option?
    let optionTitle: (Option) -> LocalizedStringKey
    let onSelect: (Option) -> Void
    let surface: DanmakuControlSurface

    var body: some View {
        switch surface {
        case .settings:
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label {
                        Text(title)
                    } icon: {
                        SettingsIcon(symbol: symbol)
                    }
                    Spacer(minLength: 8)
                    if let fallbackValueLabel {
                        Text(verbatim: fallbackValueLabel)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                segments
            }
        case .overlay, .sheet:
            HStack(spacing: 8) {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(surface == .overlay ? Color.white.opacity(0.78) : Color.secondary)
                    .frame(width: 60, alignment: .leading)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                segments
            }
        }
    }

    private var segments: some View {
        HStack(spacing: 5) {
            ForEach(options) { option in
                let active = selected == option
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onSelect(option)
                } label: {
                    Text(optionTitle(option))
                        .font(.caption.weight(active ? .semibold : .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                        .foregroundStyle(danmakuPillForeground(isOn: active, surface: surface))
                        .padding(.horizontal, 4)
                        .padding(.vertical, surface == .overlay ? 5 : 6.5)
                        .frame(maxWidth: .infinity)
                        .background(danmakuPillBackground(isOn: active, surface: surface), in: Capsule())
                        .overlay {
                            Capsule()
                                .strokeBorder(danmakuPillStroke(isOn: active, surface: surface), lineWidth: 0.8)
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.borderless)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }
}

private struct DanmakuAreaSelectorRow: View {
    @Binding var displayArea: Double
    let surface: DanmakuControlSurface

    var body: some View {
        let matched = DanmakuAreaPreset.matching(displayArea)
        let customLabel = matched == nil
            ? danmakuPercent(DanmakuRenderPreferences.effectiveDisplayArea(displayArea))
            : nil
        DanmakuChoiceSegmentRow(
            title: "Display Area",
            symbol: "rectangle.split.1x2",
            fallbackValueLabel: customLabel,
            options: DanmakuAreaPreset.allCases,
            selected: matched,
            optionTitle: \.titleKey,
            onSelect: { displayArea = $0.fraction },
            surface: surface
        )
    }
}

private struct DanmakuSpeedSelectorRow: View {
    @Binding var scrollLifetime: Double
    let surface: DanmakuControlSurface

    var body: some View {
        let selected = DanmakuSpeedPreset.nearest(for: scrollLifetime)
        DanmakuChoiceSegmentRow(
            // Disambiguates from playback rate "Speed" ("倍速") in zh-Hans.
            title: "Danmaku Speed",
            symbol: "hare",
            fallbackValueLabel: nil,
            options: DanmakuSpeedPreset.allCases,
            selected: selected,
            optionTitle: \.titleKey,
            onSelect: { scrollLifetime = $0.scrollLifetime },
            surface: surface
        )
    }
}

private struct DanmakuValueStepperRow: View {
    let title: LocalizedStringKey
    let accessibilityTitle: String
    let symbol: String
    let valueLabel: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let surface: DanmakuControlSurface

    private var canDecrement: Bool {
        value > range.lowerBound + 0.0001
    }

    private var canIncrement: Bool {
        value < range.upperBound - 0.0001
    }

    var body: some View {
        HStack(spacing: 8) {
            switch surface {
            case .settings:
                Label {
                    Text(title)
                } icon: {
                    SettingsIcon(symbol: symbol)
                }
            case .overlay, .sheet:
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(surface == .overlay ? Color.white.opacity(0.78) : Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                stepButton(
                    symbol: "minus",
                    enabled: canDecrement,
                    accessibilityLabel: String(format: String(localized: "Decrease %@"), accessibilityTitle)
                ) {
                    nudge(by: -step)
                }

                Text(verbatim: valueLabel)
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(surface == .overlay ? Color.white : Color.primary)
                    .frame(minWidth: 46, alignment: .center)

                stepButton(
                    symbol: "plus",
                    enabled: canIncrement,
                    accessibilityLabel: String(format: String(localized: "Increase %@"), accessibilityTitle)
                ) {
                    nudge(by: step)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(verbatim: valueLabel))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                if canIncrement { nudge(by: step) }
            case .decrement:
                if canDecrement { nudge(by: -step) }
            @unknown default:
                break
            }
        }
    }

    private func nudge(by delta: Double) {
        let raw = value + delta
        let stepped = ((raw / step).rounded()) * step
        let clamped = min(range.upperBound, max(range.lowerBound, stepped))
        guard abs(clamped - value) > 0.0001 else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        value = clamped
    }

    private func stepButton(
        symbol: String,
        enabled: Bool,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.caption.weight(.bold))
                .foregroundStyle(stepButtonForeground(enabled: enabled))
                .frame(width: surface == .overlay ? 32 : 36, height: surface == .overlay ? 26 : 30)
                .background(stepButtonBackground(enabled: enabled), in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(
                            surface == .overlay ? Color.white.opacity(enabled ? 0.18 : 0.08) : Color.clear,
                            lineWidth: 0.8
                        )
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.borderless)
        .buttonRepeatBehavior(.enabled)
        .disabled(!enabled)
        .accessibilityLabel(Text(verbatim: accessibilityLabel))
    }

    private func stepButtonForeground(enabled: Bool) -> Color {
        switch surface {
        case .overlay:
            enabled ? .white : .white.opacity(0.28)
        case .settings, .sheet:
            enabled ? Color.biliAccent : Color.secondary.opacity(0.35)
        }
    }

    private func stepButtonBackground(enabled: Bool) -> Color {
        switch surface {
        case .overlay:
            enabled ? .white.opacity(0.14) : .white.opacity(0.05)
        case .settings, .sheet:
            enabled ? Color.biliAccent.opacity(0.14) : AppFill.inset
        }
    }
}

private struct DanmakuTypeSelectorRow: View {
    @Binding var showScroll: Bool
    @Binding var showTop: Bool
    @Binding var showBottom: Bool
    let surface: DanmakuControlSurface

    var body: some View {
        switch surface {
        case .settings:
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    settingsHeader
                    Spacer(minLength: 8)
                    pillsRow(equalWidth: false)
                }
                VStack(alignment: .leading, spacing: 8) {
                    settingsHeader
                    pillsRow(equalWidth: true)
                }
            }
        case .overlay, .sheet:
            pillsRow(equalWidth: true)
        }
    }

    private var settingsHeader: some View {
        Label {
            Text("Types")
        } icon: {
            SettingsIcon(symbol: "line.3.horizontal")
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func pillsRow(equalWidth: Bool) -> some View {
        HStack(spacing: 6) {
            DanmakuTogglePill(
                title: "Scroll",
                symbol: "arrow.left.and.right",
                isOn: $showScroll,
                equalWidth: equalWidth,
                surface: surface
            )
            // Disambiguates from comment sort "Top" ("最热") in zh-Hans.
            DanmakuTogglePill(
                title: "Top Position",
                symbol: "arrow.up",
                isOn: $showTop,
                equalWidth: equalWidth,
                surface: surface
            )
            DanmakuTogglePill(
                title: "Bottom",
                symbol: "arrow.down",
                isOn: $showBottom,
                equalWidth: equalWidth,
                surface: surface
            )
        }
    }
}

@MainActor
private func danmakuPillForeground(isOn: Bool, surface: DanmakuControlSurface) -> Color {
    switch surface {
    case .overlay:
        isOn ? .white : .white.opacity(0.72)
    case .settings, .sheet:
        isOn ? Color.biliAccent : .secondary
    }
}

@MainActor
private func danmakuPillBackground(isOn: Bool, surface: DanmakuControlSurface) -> Color {
    switch surface {
    case .overlay:
        isOn ? AccentStore.shared.badgeFill : .white.opacity(0.10)
    case .settings, .sheet:
        isOn ? Color.biliAccent.opacity(0.15) : AppFill.inset
    }
}

@MainActor
private func danmakuPillStroke(isOn: Bool, surface: DanmakuControlSurface) -> Color {
    switch surface {
    case .overlay:
        isOn ? .white.opacity(0.26) : .white.opacity(0.14)
    case .settings, .sheet:
        isOn ? Color.biliAccent.opacity(0.55) : .clear
    }
}

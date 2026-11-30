import SwiftUI
import UIKit

struct FavoriteSmartBatchSheet: View {
    private enum SliceMode: String, CaseIterable, Identifiable {
        case first
        case last
        case range
        case all

        var id: String { rawValue }

        var label: String {
            switch self {
            case .first: String(localized: "First N")
            case .last: String(localized: "Last N")
            case .range: String(localized: "Range")
            case .all: String(localized: "All Matches")
            }
        }
    }

    private enum DurationMode: String, CaseIterable, Identifiable {
        case any
        case underFiveMinutes
        case fiveToThirtyMinutes
        case overThirtyMinutes
        case custom

        var id: String { rawValue }

        var label: String {
            switch self {
            case .any: String(localized: "Any Duration")
            case .underFiveMinutes: String(localized: "Under 5 min")
            case .fiveToThirtyMinutes: String(localized: "5-30 min")
            case .overThirtyMinutes: String(localized: "Over 30 min")
            case .custom: String(localized: "Custom")
            }
        }
    }

    @State private var organizer: FavoriteBatchOrganizerViewModel
    @State private var sliceMode: SliceMode = .first
    @State private var sliceCountText = "100"
    @State private var rangeStartText = "1"
    @State private var rangeEndText = "100"
    @State private var durationMode: DurationMode = .any
    @State private var customMinMinutesText = ""
    @State private var customMaxMinutesText = ""
    @State private var keywordDraft = ""
    @State private var showFiltersExpanded = false
    @State private var showPreviewSheet = false
    @State private var showRemoveConfirm = false
    @Environment(\.dismiss) private var dismiss

    init(
        sourceMediaID: Int,
        sourceTitle: String,
        sourceOwnerMid: Int,
        accountID: String,
        partitions: [FavoritePartitionCount],
        reportedTotalCount: Int?,
        onDidCompleteMutation: @escaping @MainActor (FavoriteBatchOrganizerViewModel.ExecutionOutcome) async -> Void
    ) {
        _organizer = State(
            initialValue: FavoriteBatchOrganizerViewModel(
                sourceMediaID: sourceMediaID,
                sourceTitle: sourceTitle,
                sourceOwnerMid: sourceOwnerMid,
                accountID: accountID,
                partitions: partitions,
                reportedTotalCount: reportedTotalCount,
                onDidCompleteMutation: onDidCompleteMutation
            )
        )
    }

    private var activeFilterCount: Int {
        var count = 0
        if organizer.rule.tid > 0 { count += 1 }
        if !organizer.rule.normalizedKeyword.isEmpty { count += 1 }
        if organizer.rule.duration.isActive { count += 1 }
        if organizer.rule.availability.isActive { count += 1 }
        return count
    }

    var body: some View {
        let nav = NavigationStack {
            applyFormChrome(to: organizerForm)
        }
        return applySheetPresentation(to: applyChangeObservers(to: nav))
    }

    private var organizerForm: some View {
        Form {
            ruleAndSliceSection
                .disabled(organizer.isExecuting)
            optionalFiltersSection
                .disabled(organizer.isExecuting)
            scanSummarySection
                .disabled(organizer.isExecuting)
            actionSection
                .disabled(organizer.isExecuting)
            if organizer.action.requiresDestination {
                destinationSection
                    .disabled(organizer.isExecuting)
            }
            executionSection
        }
    }

    private func applyFormChrome<Content: View>(to content: Content) -> some View {
        content
            .readableFormWidth(.ambientBrowse)
            .navigationTitle("Smart Batch Organize")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { sheetToolbar }
            .sheet(isPresented: $showPreviewSheet) {
                FavoriteSmartBatchPreviewSheet(organizer: organizer)
            }
            .confirmationDialog(
                String(
                    format: String(localized: "Remove %lld videos from this folder?"),
                    organizer.effectiveExecutionCount
                ),
                isPresented: $showRemoveConfirm,
                titleVisibility: .visible
            ) {
                Button("Remove from Folder", role: .destructive) {
                    organizer.startExecution()
                }
            }
    }

    private func applyChangeObservers<Content: View>(to content: Content) -> some View {
        content
            .task { await organizer.prepareInitialData() }
            .task(id: keywordDraft) {
                let normalizedDraft = keywordDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard normalizedDraft != organizer.rule.normalizedKeyword else { return }
                try? await Task.sleep(for: .milliseconds(420))
                guard !Task.isCancelled else { return }
                organizer.rule.keyword = normalizedDraft
                organizer.triggerScan()
            }
            .onChange(of: organizer.rule.sortBasis) { _, _ in
                organizer.triggerScan()
            }
            .onChange(of: organizer.rule.tid) { _, _ in
                organizer.triggerScan()
            }
            .onChange(of: organizer.rule.availability) { _, _ in
                organizer.triggerScan()
            }
            .onChange(of: organizer.rule.duration) { _, _ in
                organizer.triggerScan()
            }
            .onDisappear { organizer.cancelAllWork() }
    }

    private func applySheetPresentation<Content: View>(to content: Content) -> some View {
        content
            .accentContentBoundary()
            .appAdaptiveSheet(padSizing: .form)
            .interactiveDismissDisabled(organizer.isExecuting)
    }

    @ToolbarContentBuilder
    private var sheetToolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Close") { dismiss() }
                .disabled(organizer.isExecuting)
        }
        ToolbarItem(placement: .primaryAction) {
            if organizer.isScanning {
                ProgressView()
            } else {
                Button {
                    organizer.triggerScan(forceReload: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(organizer.isExecuting)
                .accessibilityLabel(Text("Rescan Folder"))
            }
        }
    }

    // MARK: - Section 1: Rule & Slice

    private var ruleAndSliceSection: some View {
        Section {
            Picker("Sort Order", selection: $organizer.rule.sortBasis) {
                ForEach(FavoriteBatchSortBasis.allCases) { basis in
                    Text(basis.label).tag(basis)
                }
            }

            Picker("Selection Scope", selection: $sliceMode) {
                ForEach(SliceMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: sliceMode) { _, _ in
                syncSliceRule()
            }

            if sliceMode == .first || sliceMode == .last {
                presetCountRow
                customCountRow
            } else if sliceMode == .range {
                rangeInputRow
            }
        } header: {
            Text("Selection Rule")
        } footer: {
            Text(ruleFooterText)
        }
    }

    private var presetCountRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(FavoriteBatchLimits.presetCounts, id: \.self) { count in
                    let isSelected = Int(sliceCountText) == count
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        sliceCountText = String(count)
                        syncSliceRule()
                    } label: {
                        Text(verbatim: "\(count)")
                            .font(.subheadline.weight(isSelected ? .semibold : .medium))
                            .monospacedDigit()
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                isSelected ? AnyShapeStyle(Color.biliAccent) : AnyShapeStyle(AppFill.inset),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
        .listRowBackground(AppFill.card)
    }

    private var customCountRow: some View {
        HStack {
            Text("Custom Count")
            Spacer()
            TextField("", text: $sliceCountText, prompt: Text(verbatim: "100"))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 96)
                .onChange(of: sliceCountText) { _, _ in
                    syncSliceRule()
                }
        }
        .listRowBackground(AppFill.card)
    }

    private var rangeInputRow: some View {
        HStack(spacing: 12) {
            Text("Index Range (1-based)")
            Spacer()
            TextField("", text: $rangeStartText, prompt: Text(verbatim: "1"))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 64)
                .onChange(of: rangeStartText) { _, _ in syncSliceRule() }
            Text(verbatim: "~")
                .foregroundStyle(.secondary)
            TextField("", text: $rangeEndText, prompt: Text(verbatim: "100"))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 64)
                .onChange(of: rangeEndText) { _, _ in syncSliceRule() }
        }
        .listRowBackground(AppFill.card)
    }

    private var ruleFooterText: String {
        if let total = organizer.reportedTotalCount, total > 0 {
            return String(
                format: String(localized: "Current folder: %@ (%lld items)"),
                organizer.sourceTitle,
                total
            )
        }
        return organizer.sourceTitle
    }

    // MARK: - Section 2: Optional Deep Filters

    private var optionalFiltersSection: some View {
        Section {
            DisclosureGroup(isExpanded: $showFiltersExpanded) {
                if !organizer.partitions.isEmpty {
                    Picker("Partition", selection: $organizer.rule.tid) {
                        Text("All Partitions").tag(0)
                        ForEach(organizer.partitions) { partition in
                            Text(verbatim: "\(partition.name) (\(partition.count))").tag(partition.tid)
                        }
                    }
                }

                HStack {
                    TextField("Keyword (title or uploader)", text: $keywordDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .onSubmit {
                            organizer.rule.keyword = keywordDraft
                            organizer.triggerScan()
                        }
                    if !keywordDraft.isEmpty {
                        Button {
                            keywordDraft = ""
                            organizer.rule.keyword = ""
                            organizer.triggerScan()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }

                Picker("Duration", selection: $durationMode) {
                    ForEach(DurationMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .onChange(of: durationMode) { _, _ in
                    syncDurationFilter()
                }

                if durationMode == .custom {
                    customDurationRow
                }

                Picker("Video Status", selection: $organizer.rule.availability) {
                    ForEach(FavoriteBatchAvailabilityFilter.allCases) { filter in
                        Text(filter.label).tag(filter)
                    }
                }
            } label: {
                HStack {
                    Label("Optional Filters", systemImage: "line.3.horizontal.decrease.circle")
                    Spacer()
                    if activeFilterCount > 0 {
                        Text(String(format: String(localized: "%lld active"), activeFilterCount))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.biliAccent)
                    } else {
                        Text("None")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .listRowBackground(AppFill.card)
        }
    }

    private var customDurationRow: some View {
        HStack(spacing: 10) {
            Text("Minutes")
            Spacer()
            TextField("Min", text: $customMinMinutesText)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 60)
                .onChange(of: customMinMinutesText) { _, _ in syncDurationFilter() }
            Text(verbatim: "-")
                .foregroundStyle(.secondary)
            TextField("Max", text: $customMaxMinutesText)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 60)
                .onChange(of: customMaxMinutesText) { _, _ in syncDurationFilter() }
        }
    }

    // MARK: - Section 3: Scan Summary & Preview

    private var scanSummarySection: some View {
        Section("Match Summary") {
            switch organizer.scanState {
            case .idle, .scanningFast:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Fast-scanning folder ID snapshot…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .listRowBackground(AppFill.card)

            case .scanningDeep(let page, let scanned):
                HStack(spacing: 10) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(format: String(localized: "Scanning page %lld…"), page))
                            .font(.subheadline.weight(.medium))
                        Text(String(format: String(localized: "%lld items scanned"), scanned))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Spacer()
                    Button("Cancel", role: .destructive) {
                        organizer.cancelScan()
                    }
                    .font(.subheadline)
                }
                .listRowBackground(AppFill.card)

            case .cancelled:
                HStack {
                    Label("Scan Cancelled", systemImage: "stop.circle")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Rescan") {
                        organizer.triggerScan()
                    }
                    .font(.subheadline.weight(.medium))
                }
                .listRowBackground(AppFill.card)

            case .failed(let message):
                VStack(alignment: .leading, spacing: 8) {
                    Label("Scan Failed", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Retry") {
                        organizer.triggerScan(forceReload: true)
                    }
                    .buttonStyle(.bordered)
                }
                .listRowBackground(AppFill.card)

            case .ready(let usedFastChannel, let totalScanned):
                readySummaryRows(usedFastChannel: usedFastChannel, totalScanned: totalScanned)
            }
        }
    }

    @ViewBuilder
    private func readySummaryRows(usedFastChannel: Bool, totalScanned: Int) -> some View {
        let summary = organizer.summary
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(
                    String(
                        format: String(localized: "%lld ready to process"),
                        organizer.effectiveExecutionCount
                    )
                )
                .font(.headline)
                .monospacedDigit()
                Spacer()
                Text(
                    usedFastChannel
                        ? String(localized: "Fast ID Channel")
                        : String(localized: "Full Scan")
                )
                .font(.caption2.weight(.semibold))
                .foregroundStyle(usedFastChannel ? Color.biliAccent : Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(AppFill.inset, in: Capsule())
            }

            Text(
                String(
                    format: String(localized: "Scanned %lld / Matched %lld / Excluded %lld"),
                    totalScanned,
                    summary.matchedCandidates.count,
                    summary.excludedCount
                )
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()

            if summary.skippedUnavailableCount > 0 {
                Label(
                    String(
                        format: String(localized: "Skipping %lld unavailable or non-video items"),
                        summary.skippedUnavailableCount
                    ),
                    systemImage: "exclamationmark.circle"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }

            if organizer.action == .addToWatchLater && summary.truncatedWatchLaterCount > 0 {
                Label(
                    String(
                        format: String(
                            localized: "Watch Later supports up to 100 items (%lld truncated)"
                        ),
                        summary.truncatedWatchLaterCount
                    ),
                    systemImage: "clock.badge.exclamationmark"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }
        }
        .listRowBackground(AppFill.card)

        Button {
            showPreviewSheet = true
            Task { await organizer.enableDetailedPreviewAndScan() }
        } label: {
            HStack {
                Label("Preview & Fine-Tune Matches", systemImage: "checklist")
                Spacer()
                if summary.excludedCount > 0 {
                    Text(String(format: String(localized: "%lld excluded"), summary.excludedCount))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .listRowBackground(AppFill.card)
    }

    // MARK: - Section 4: Action

    private var actionSection: some View {
        Section("Batch Action") {
            Picker("Action", selection: $organizer.action) {
                ForEach(FavoriteBatchActionKind.allCases) { kind in
                    Label(kind.title, systemImage: kind.systemImage).tag(kind)
                }
            }
            .listRowBackground(AppFill.card)
        }
    }

    // MARK: - Section 5: Destination & Volume Planner

    private var destinationSection: some View {
        Section {
            Picker("Target", selection: $organizer.destinationMode) {
                ForEach(FavoriteBatchOrganizerViewModel.DestinationMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .listRowBackground(AppFill.card)

            if organizer.destinationMode == .existing {
                existingFolderPickerRows
            } else {
                newFolderInputRows
            }

            Toggle(isOn: $organizer.autoSplitOverflow) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Auto-Split Over 1,000 Items")
                    Text("Creates numbered folders with the same privacy when full")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .listRowBackground(AppFill.card)

            if let plan = organizer.volumePlan, (!plan.segments.isEmpty || plan.droppedOverflowCount > 0) {
                volumePlanPreviewRow(plan)
            }
        } header: {
            Text("Destination & Capacity")
        }
    }

    @ViewBuilder
    private var existingFolderPickerRows: some View {
        if organizer.isLoadingFolders {
            HStack(spacing: 10) {
                ProgressView()
                Text("Loading folders…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .listRowBackground(AppFill.card)
        } else if let error = organizer.foldersError {
            VStack(alignment: .leading, spacing: 6) {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Retry") {
                    Task { await organizer.loadFoldersIfNeeded(force: true) }
                }
            }
            .listRowBackground(AppFill.card)
        } else if organizer.availableFolders.isEmpty {
            Text("No other folders available. Switch to New Folder above.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .listRowBackground(AppFill.card)
        } else {
            ForEach(organizer.availableFolders) { folder in
                existingFolderRow(folder)
            }
        }
    }

    private func existingFolderRow(_ folder: FavoriteFolderResult.FavoriteFolder) -> some View {
        let count = max(0, folder.mediaCount ?? 0)
        let remaining = max(0, FavoriteBatchLimits.folderCapacity - count)
        let isSelected = organizer.selectedExistingFolderID == folder.id
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            organizer.selectedExistingFolderID = folder.id
        } label: {
            HStack(spacing: 10) {
                FolderIconView(size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(folder.title)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if folder.isPrivate {
                            Image(systemName: "lock.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(
                        String(
                            format: String(localized: "Saved %lld / 1000 / %lld slots left"),
                            count,
                            remaining
                        )
                    )
                    .font(.caption2)
                    .foregroundStyle(remaining == 0 ? Color.orange : Color.secondary)
                    .monospacedDigit()
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.biliAccent)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(AppFill.card)
    }

    @ViewBuilder
    private var newFolderInputRows: some View {
        TextField("Folder Title", text: $organizer.newFolderTitle)
            .listRowBackground(AppFill.card)

        TextField("Description (optional)", text: $organizer.newFolderIntro, axis: .vertical)
            .lineLimit(2 ... 4)
            .listRowBackground(AppFill.card)

        Toggle(isOn: $organizer.newFolderIsPrivate) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Private Folder")
                        .fontWeight(.medium)
                    Text("Only visible to you")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: organizer.newFolderIsPrivate ? "lock.fill" : "lock.open")
                    .foregroundStyle(organizer.newFolderIsPrivate ? Color.biliAccent : Color.secondary)
            }
        }
        .listRowBackground(AppFill.card)
    }

    private func volumePlanPreviewRow(_ plan: FavoriteBatchVolumePlan) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Transfer Plan")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ForEach(plan.segments) { segment in
                HStack(spacing: 6) {
                    Image(systemName: segment.target.isNewFolder ? "folder.badge.plus" : "folder")
                        .font(.caption)
                        .foregroundStyle(Color.biliAccent)
                    Text(segment.target.title)
                        .font(.caption)
                        .lineLimit(1)
                    if segment.target.isPrivate {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(String(format: String(localized: "%lld items"), segment.count))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            if plan.droppedOverflowCount > 0 {
                Label(
                    String(
                        format: String(
                            localized: "%lld overflow items skipped (folder 1,000-item limit)"
                        ),
                        plan.droppedOverflowCount
                    ),
                    systemImage: "exclamationmark.triangle"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }
        }
        .listRowBackground(AppFill.card)
    }

    // MARK: - Section 6: Execution State & Action

    private var executionSection: some View {
        Section {
            switch organizer.executionPhase {
            case .idle:
                Button(role: organizer.action == .removeFromCurrent ? .destructive : nil) {
                    if organizer.action.requiresConfirmation {
                        showRemoveConfirm = true
                    } else {
                        organizer.startExecution()
                    }
                } label: {
                    HStack {
                        Spacer()
                        Label(primaryActionButtonTitle, systemImage: organizer.action.systemImage)
                            .fontWeight(.semibold)
                        Spacer()
                    }
                }
                .disabled(!organizer.canStartExecution)
                .listRowBackground(AppFill.card)

            case .running(
                let completedCount,
                let totalCount,
                let currentTargetTitle,
                let completedBatches,
                let totalBatches,
                let stoppingAfterCurrentBatch
            ):
                runningProgressContent(
                    completedCount: completedCount,
                    totalCount: totalCount,
                    currentTargetTitle: currentTargetTitle,
                    completedBatches: completedBatches,
                    totalBatches: totalBatches,
                    stoppingAfterCurrentBatch: stoppingAfterCurrentBatch
                )

            case .finished(let outcome):
                finishedOutcomeContent(outcome)

            case .failed(let message, let completedCount, let totalCount):
                failedExecutionContent(
                    message: message,
                    completedCount: completedCount,
                    totalCount: totalCount
                )
            }
        }
    }

    @ViewBuilder
    private func runningProgressContent(
        completedCount: Int,
        totalCount: Int,
        currentTargetTitle: String?,
        completedBatches: Int,
        totalBatches: Int,
        stoppingAfterCurrentBatch: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ProgressView(value: Double(completedCount), total: Double(max(1, totalCount)))
                .tint(Color.biliAccent)

            HStack {
                Text(
                    String(
                        format: String(localized: "Processed %lld / %lld"),
                        completedCount,
                        totalCount
                    )
                )
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                Spacer()
                Text(
                    String(
                        format: String(localized: "Batch %lld / %lld"),
                        completedBatches,
                        totalBatches
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }

            if let target = currentTargetTitle, !target.isEmpty {
                Text(String(format: String(localized: "Target: %@"), target))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Button(role: .destructive) {
                organizer.stopAfterCurrentBatch()
            } label: {
                HStack {
                    Spacer()
                    Text(
                        stoppingAfterCurrentBatch
                            ? String(localized: "Stopping after current batch…")
                            : String(localized: "Stop Remaining Batches")
                    )
                    .fontWeight(.medium)
                    Spacer()
                }
            }
            .buttonStyle(.bordered)
            .disabled(stoppingAfterCurrentBatch)
        }
        .listRowBackground(AppFill.card)
    }

    @ViewBuilder
    private func finishedOutcomeContent(_ outcome: FavoriteBatchOrganizerViewModel.ExecutionOutcome) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(
                outcome.stoppedEarly
                    ? String(localized: "Batch Stopped Early")
                    : String(localized: "Batch Completed"),
                systemImage: outcome.stoppedEarly ? "pause.circle.fill" : "checkmark.circle.fill"
            )
            .font(.headline)
            .foregroundStyle(outcome.stoppedEarly ? .orange : .green)

            Text(
                String(
                    format: String(localized: "Succeeded %lld / %lld items"),
                    outcome.completedCount,
                    outcome.totalCount
                )
            )
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .monospacedDigit()

            if !outcome.createdFolderTitles.isEmpty {
                Text(
                    String(
                        format: String(localized: "Created folders: %@"),
                        outcome.createdFolderTitles.joined(separator: " / ")
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Button("Done") {
                    dismiss()
                }
                .buttonStyle(.borderedProminent)

                Button("Run Another Rule") {
                    organizer.resetExecutionState()
                    organizer.triggerScan(forceReload: true)
                }
                .buttonStyle(.bordered)
            }
            .padding(.top, 4)
        }
        .listRowBackground(AppFill.card)
    }

    @ViewBuilder
    private func failedExecutionContent(
        message: String,
        completedCount: Int,
        totalCount: Int
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Operation Failed", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.red)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
            if completedCount > 0 {
                Text(
                    String(
                        format: String(localized: "Completed %lld / %lld before error"),
                        completedCount,
                        totalCount
                    )
                )
                .font(.caption)
                .foregroundStyle(.orange)
                .monospacedDigit()
            }
            Button("Reset") {
                organizer.resetExecutionState()
                organizer.triggerScan(forceReload: true)
            }
            .buttonStyle(.bordered)
        }
        .listRowBackground(AppFill.card)
    }

    private var primaryActionButtonTitle: String {
        let count = organizer.effectiveExecutionCount
        switch organizer.action {
        case .moveToFolder:
            return String(format: String(localized: "Move %lld Items"), count)
        case .copyToFolder:
            return String(format: String(localized: "Copy %lld Items"), count)
        case .removeFromCurrent:
            return String(format: String(localized: "Remove %lld Items"), count)
        case .addToWatchLater:
            return String(format: String(localized: "Add %lld Items to Watch Later"), count)
        }
    }

    // MARK: - Rule Sync Helpers

    private func syncSliceRule() {
        switch sliceMode {
        case .first:
            let value = max(1, Int(sliceCountText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 100)
            organizer.rule.slice = .first(value)
        case .last:
            let value = max(1, Int(sliceCountText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 100)
            organizer.rule.slice = .last(value)
        case .range:
            let start = max(1, Int(rangeStartText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1)
            let end = max(1, Int(rangeEndText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? start)
            organizer.rule.slice = .range(start: start, end: end)
        case .all:
            organizer.rule.slice = .all
        }
    }

    private func syncDurationFilter() {
        switch durationMode {
        case .any:
            organizer.rule.duration = .any
        case .underFiveMinutes:
            organizer.rule.duration = .underFiveMinutes
        case .fiveToThirtyMinutes:
            organizer.rule.duration = .fiveToThirtyMinutes
        case .overThirtyMinutes:
            organizer.rule.duration = .overThirtyMinutes
        case .custom:
            let minVal = Int(customMinMinutesText.trimmingCharacters(in: .whitespacesAndNewlines))
            let maxVal = Int(customMaxMinutesText.trimmingCharacters(in: .whitespacesAndNewlines))
            organizer.rule.duration = .custom(minMinutes: minVal, maxMinutes: maxVal)
        }
    }
}

// MARK: - Detailed Preview & Manual Fine-Tune Sheet

private struct FavoriteSmartBatchPreviewSheet: View {
    let organizer: FavoriteBatchOrganizerViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            previewContent
                .navigationTitle("Preview Matches")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { previewToolbar }
        }
        .accentContentBoundary()
        .appAdaptiveSheet(padSizing: .form)
    }

    @ViewBuilder
    private var previewContent: some View {
        switch organizer.scanState {
        case .idle, .scanningFast:
            ProgressView("Loading video details…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .scanningDeep(let page, let scanned):
            VStack(spacing: 14) {
                ProgressView()
                Text(String(format: String(localized: "Scanning page %lld…"), page))
                    .font(.headline)
                Text(String(format: String(localized: "%lld items scanned"), scanned))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Button("Cancel", role: .destructive) {
                    organizer.cancelScan()
                }
                .buttonStyle(.bordered)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .cancelled:
            ContentUnavailableView {
                Label("Scan Cancelled", systemImage: "stop.circle")
            } actions: {
                Button("Rescan") {
                    Task { await organizer.enableDetailedPreviewAndScan() }
                }
                .buttonStyle(.borderedProminent)
            }

        case .failed(let message):
            ContentUnavailableView {
                Label("Scan Failed", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Retry") {
                    organizer.triggerScan(forceReload: true)
                }
                .buttonStyle(.borderedProminent)
            }

        case .ready:
            let items = organizer.summary.matchedCandidates
            if items.isEmpty {
                ContentUnavailableView("No Matching Videos", systemImage: "line.3.horizontal.decrease.circle")
            } else {
                List(items) { candidate in
                    previewRow(candidate)
                }
            }
        }
    }

    private func previewRow(_ candidate: FavoriteBatchCandidate) -> some View {
        let isIncluded = !organizer.excludedResourceKeys.contains(candidate.resourceKey)
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            organizer.toggleExclusion(for: candidate.resourceKey)
        } label: {
            previewRowContent(candidate, isIncluded: isIncluded)
        }
        .buttonStyle(.plain)
        .listRowBackground(AppFill.card)
    }

    private func previewRowContent(_ candidate: FavoriteBatchCandidate, isIncluded: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: isIncluded ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(isIncluded ? Color.biliAccent : Color.secondary)

            if let cover = candidate.cover, !cover.isEmpty {
                VideoCoverImage(sources: VideoCoverSources(widescreen: cover), width: 92)
                    .opacity(candidate.isKnownUnavailable ? 0.55 : 1.0)
                    .videoCoverFrame(cornerRadius: AppRadius.thumbnail)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: candidate.title ?? candidate.bvid ?? "av\(candidate.aid)")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .opacity(isIncluded ? 1.0 : 0.55)

                previewRowMeta(candidate)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
    }

    private func previewRowMeta(_ candidate: FavoriteBatchCandidate) -> some View {
        HStack(spacing: 6) {
            if let upper = candidate.upperName, !upper.isEmpty {
                Text(upper)
                    .lineLimit(1)
            }
            if let duration = candidate.duration, duration > 0 {
                Text(verbatim: "/")
                Text(FormatUtils.duration(duration))
                    .monospacedDigit()
            }
            if candidate.isKnownUnavailable {
                Text("Unavailable")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.orange)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    @ToolbarContentBuilder
    private var previewToolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            if !organizer.excludedResourceKeys.isEmpty {
                Button("Restore All") {
                    organizer.clearExclusions()
                }
            }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("Done") { dismiss() }
                .fontWeight(.semibold)
        }
    }
}

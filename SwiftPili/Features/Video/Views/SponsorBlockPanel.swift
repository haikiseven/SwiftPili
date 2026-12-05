import SwiftUI

struct SponsorBlockPanel: View {
    enum Surface {
        case sheet
        case overlay
    }

    let vm: PlayerViewModel
    var surface: Surface = .sheet
    var onClose: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    private var manager: SponsorBlockManager { SponsorBlockManager.shared }

    // Submission draft — marks captured from the playhead.
    @State private var draftSource: SponsorBlockSource?
    @State private var pendingSubmission: PendingSubmission?
    @State private var markStart: Double?
    @State private var markEnd: Double?
    @State private var category: SponsorCategory = .sponsor
    @State private var actionType: SponsorActionType = .skip
    @State private var submitting = false
    @State private var voting: String?
    @State private var errorMessage: String?
    private struct PendingSubmission {
        let payload: SponsorBlockSubmission
        let source: SponsorBlockSource
    }

    private var playbackSource: SponsorBlockSource? { vm.sponsorBlockSource }

    var body: some View {
        accentedBody
            .accentContentBoundary()
            .onChange(of: playbackSource) {
                clearDraft()
                pendingSubmission = nil
                errorMessage = nil
            }
    }

    @ViewBuilder private var accentedBody: some View {
        switch surface {
        case .sheet:
            NavigationStack {
                panelList
                    .navigationTitle("SponsorBlock")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { closePanel() }
                        }
                    }
            }
            .appAdaptiveSheet(
                compactDetents: [.medium, .large],
                padSizing: .form,
                interactiveUpThrough: .medium
            )

        case .overlay:
            let shape = RoundedRectangle(cornerRadius: AppRadius.panel, style: .continuous)
            VStack(spacing: 0) {
                HStack {
                    Text("SponsorBlock")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Spacer()
                    Button("Done") { closePanel() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.biliAccent)
                        .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                Divider().overlay(.white.opacity(0.12))

                panelList
                    .scrollContentBackground(.hidden)
            }
            .frame(width: 348)
            .clipShape(shape)
            .appGlass(in: shape)
            .environment(\.colorScheme, .dark)
        }
    }

    private var panelList: some View {
        List {
            segmentsSection
            submitSection
        }
        .alert(
            "SponsorBlock",
            isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func closePanel() {
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }

    // MARK: Segments

    private var segmentsSection: some View {
        Section {
            let segments = playbackSource == nil ? [] : manager.segments
            if segments.isEmpty {
                Text(playbackSource != nil && manager.isLoading ? "Loading…" : "No segments for this video yet.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(segments) { seg in
                    segmentRow(seg)
                }
            }
        } header: {
            Text("Segments")
        }
    }

    private func segmentRow(_ seg: SponsorSegment) -> some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: AppRadius.badge)
                .fill(seg.category.color)
                .frame(width: 6, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(seg.category.displayName)
                    .font(.subheadline.weight(.medium))
                Text(seg.isPOI
                    ? FormatUtils.duration(Int(seg.start))
                    : "\(FormatUtils.duration(Int(seg.start))) – \(FormatUtils.duration(Int(seg.end)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                jump(to: seg)
            } label: {
                Image(systemName: "arrow.right.to.line")
            }
            .buttonStyle(.borderless)

            if voting == seg.uuid {
                ProgressView()
            } else {
                Button {
                    Task { await vote(seg, type: 1) }
                } label: {
                    Image(systemName: "hand.thumbsup")
                }
                .buttonStyle(.borderless)
                .disabled(voting != nil)
                Button {
                    Task { await vote(seg, type: 0) }
                } label: {
                    Image(systemName: "hand.thumbsdown")
                }
                .buttonStyle(.borderless)
                .disabled(voting != nil)
            }
        }
    }

    // MARK: Submit

    private var submitSection: some View {
        Section {
            HStack {
                Text("Start")
                Spacer()
                Text(markStart.map { FormatUtils.duration(Int($0)) } ?? "—")
                    .foregroundStyle(.secondary)
                Button("Set") { mark(isStart: true) }
                    .buttonStyle(.borderless)
                    .disabled(playbackSource == nil || submitting)
            }
            HStack {
                Text("End")
                Spacer()
                Text(markEnd.map { FormatUtils.duration(Int($0)) } ?? "—")
                    .foregroundStyle(.secondary)
                Button("Set") { mark(isStart: false) }
                    .buttonStyle(.borderless)
                    .disabled(playbackSource == nil || submitting)
            }
            Picker("Category", selection: $category) {
                ForEach(SponsorCategory.submittable) { cat in
                    Text(cat.displayName).tag(cat)
                }
            }
            // Behavior (skip vs mute) only applies to a time range — the
            // highlight category is always a point of interest.
            if category != .poiHighlight {
                Picker("Behavior", selection: $actionType) {
                    ForEach(SponsorActionType.submittable) { type in
                        Text(type.submitLabel).tag(type)
                    }
                }
                .pickerStyle(.segmented)
            }
            Button {
                pendingSubmission = submission
            } label: {
                if submitting {
                    ProgressView()
                } else {
                    Text("Submit Segment")
                }
            }
            .disabled(submitting || submission == nil)
            .confirmationDialog(
                "Submit this segment to the public SponsorBlock database?",
                isPresented: Binding(
                    get: { pendingSubmission != nil },
                    set: { if !$0 { pendingSubmission = nil } }
                ),
                titleVisibility: .visible,
                presenting: pendingSubmission
            ) { pending in
                Button("Submit") { Task { await submit(pending) } }
                Button("Cancel", role: .cancel) {}
            }
        } header: {
            Text("Submit a Segment")
        }
    }

    private var submission: PendingSubmission? {
        guard let source = draftSource, source == playbackSource,
              let start = markStart, vm.duration.isFinite, vm.duration > 0 else { return nil }
        let end: Double
        if category == .poiHighlight {
            end = start
        } else {
            guard let markEnd, markEnd > start else { return nil }
            end = markEnd
        }
        return PendingSubmission(payload: .init(
            start: start, end: end, category: category,
            actionType: category == .poiHighlight ? .poi : actionType,
            videoDuration: vm.duration
        ), source: source)
    }

    private func mark(isStart: Bool) {
        let time = vm.displayTime
        guard let source = playbackSource, time >= 0,
              Int(exactly: time.rounded(.towardZero)) != nil else { return }
        if draftSource != source { clearDraft() }
        draftSource = source
        if isStart {
            markStart = time
        } else {
            markEnd = time
        }
    }

    private func clearDraft() {
        draftSource = nil
        markStart = nil
        markEnd = nil
    }

    // MARK: Actions

    private func jump(to segment: SponsorSegment) {
        guard segment.source == playbackSource else { return }
        vm.seek(to: segment.start)
        closePanel()
    }

    private func vote(_ seg: SponsorSegment, type: Int) async {
        guard !Task.isCancelled, voting == nil, let source = playbackSource,
              source == seg.source else { return }
        voting = seg.uuid
        defer { voting = nil }
        do {
            try await manager.vote(uuid: seg.uuid, type: type)
        } catch {
            guard source == playbackSource, !Task.isCancelled, !BiliAPIRetryPolicy.isCancellation(error) else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func submit(_ pending: PendingSubmission) async {
        guard !Task.isCancelled, !submitting, pending.source == playbackSource else { return }
        submitting = true
        defer { submitting = false }
        do {
            try await manager.submit(pending.payload, source: pending.source)
            if pending.source == playbackSource, draftSource == pending.source { clearDraft() }
        } catch {
            guard pending.source == playbackSource, !Task.isCancelled,
                  !BiliAPIRetryPolicy.isCancellation(error) else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

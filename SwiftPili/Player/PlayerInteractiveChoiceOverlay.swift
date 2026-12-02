import SwiftUI
import UIKit

struct InteractiveChoiceOverlayLayout: Equatable, Sendable {
    let pillTopPadding: CGFloat
    let pillTrailingPadding: CGFloat
    let stackedLeadingPadding: CGFloat
    let stackedTrailingPadding: CGFloat
    let stackedBottomPadding: CGFloat

    static func resolve(
        isFullscreen: Bool,
        isPortraitImmersive: Bool,
        portraitPureViewEnabled: Bool,
        showControls: Bool,
        isPlaybackEnded: Bool,
        hasActiveNotice: Bool,
        hasSponsorManualSkip: Bool,
        hasActiveSubtitle: Bool,
        hasDualSubtitle: Bool,
        chromeInsets: PlayerChromeInsets
    ) -> Self {
        let pillTop: CGFloat
        if isPortraitImmersive {
            let noticeOffset: CGFloat = hasActiveNotice ? 104 : 56
            let sponsorOffset: CGFloat = (!portraitPureViewEnabled && hasSponsorManualSkip) ? 52 : 0
            pillTop = chromeInsets.top + noticeOffset + sponsorOffset
        } else if showControls || isPlaybackEnded {
            pillTop = chromeInsets.top + (isFullscreen ? 64 : 54)
        } else {
            pillTop = chromeInsets.top + 12
        }

        let pillTrailing: CGFloat = isPortraitImmersive ? 16 : (12 + chromeInsets.horizontal)

        let avoidsPortraitStoryChrome = isPortraitImmersive && !portraitPureViewEnabled
        let stackedLeading: CGFloat = avoidsPortraitStoryChrome
            ? 16
            : max(16, chromeInsets.horizontal + 12)
        let stackedTrailing: CGFloat = avoidsPortraitStoryChrome
            ? 76
            : max(16, chromeInsets.horizontal + 12)

        let baseBottom: CGFloat
        let subtitleLift: CGFloat
        if avoidsPortraitStoryChrome {
            let extraSafe = max(0, chromeInsets.bottom - PlayerChromeInsets.fullscreenBottomFloor)
            baseBottom = 224 + extraSafe
            subtitleLift = hasActiveSubtitle ? (hasDualSubtitle ? 68 : 48) : 0
        } else if isPortraitImmersive {
            baseBottom = max(56, chromeInsets.bottom + 40)
            subtitleLift = hasActiveSubtitle ? (hasDualSubtitle ? 64 : 46) : 0
        } else if isFullscreen {
            baseBottom = (showControls || isPlaybackEnded)
                ? (chromeInsets.bottom + 104)
                : (chromeInsets.bottom + 36)
            subtitleLift = hasActiveSubtitle ? (hasDualSubtitle ? 74 : 52) : 0
        } else {
            baseBottom = (showControls || isPlaybackEnded)
                ? (chromeInsets.bottom + 66)
                : (chromeInsets.bottom + 18)
            subtitleLift = hasActiveSubtitle ? (hasDualSubtitle ? 44 : 32) : 0
        }

        return Self(
            pillTopPadding: pillTop,
            pillTrailingPadding: pillTrailing,
            stackedLeadingPadding: stackedLeading,
            stackedTrailingPadding: stackedTrailing,
            stackedBottomPadding: baseBottom + subtitleLift
        )
    }
}

struct PlayerInteractiveChoiceOverlay: View {
    let player: PlayerViewModel
    let ownerLease: PlayerOwnerLease?
    let isOwner: Bool
    let isFullscreen: Bool
    let isPortraitImmersive: Bool
    let isPlaybackEnded: Bool
    let chromeInsets: PlayerChromeInsets

    @State private var showStoryTreeSheet = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var controller: InteractiveVideoController { InteractiveVideoController.shared }

    private var isInteractiveActive: Bool {
        isOwner && controller.isActive(for: ownerLease, aid: player.currentAid)
    }

    private var showsChoiceSurface: Bool {
        isOwner && controller.shouldShowChoices(for: ownerLease, aid: player.currentAid)
    }

    private var showsStoryTreePill: Bool {
        guard isInteractiveActive else { return false }
        return player.showControls
            || isPlaybackEnded
            || controller.isAwaitingEndChoice
            || showsChoiceSurface
    }

    private var showsVisibleVariables: Bool {
        isInteractiveActive
            && !controller.visibleVariables.isEmpty
            && (showsStoryTreePill || showsChoiceSurface)
    }

    private var hasDualSubtitle: Bool {
        player.activeSubtitleLan != nil
            && (player.secondarySubtitleLan != nil || player.isAutoTranslationActive)
    }

    private var layout: InteractiveChoiceOverlayLayout {
        InteractiveChoiceOverlayLayout.resolve(
            isFullscreen: isFullscreen,
            isPortraitImmersive: isPortraitImmersive,
            portraitPureViewEnabled: player.portraitPureViewEnabled,
            showControls: player.showControls,
            isPlaybackEnded: isPlaybackEnded,
            hasActiveNotice: player.activeNoticeBanner != nil,
            hasSponsorManualSkip: player.mode.usesOnlineVODServices && player.pendingSponsorManualSegment != nil,
            hasActiveSubtitle: player.hasAnyActiveSubtitle,
            hasDualSubtitle: hasDualSubtitle,
            chromeInsets: chromeInsets
        )
    }

    var body: some View {
        ZStack {
            if isInteractiveActive {
                InteractiveVideoPlaybackSyncProbe(
                    player: player,
                    ownerLease: ownerLease
                )
            }
            if showsChoiceSurface, let question = controller.activeQuestion {
                choiceLayer(question: question, choices: controller.visibleChoices)
            }
            if showsStoryTreePill || showsVisibleVariables {
                topRightAccessoryStack
            }
        }
        .sheet(isPresented: $showStoryTreeSheet) {
            InteractiveStoryTreeSheet(
                controller: controller,
                onDismiss: { showStoryTreeSheet = false }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .appStandardSheetSurface()
        }
        .onChange(of: player.currentAid) { _, _ in
            showStoryTreeSheet = false
        }
        .onChange(of: player.isFullscreen) { _, _ in
            showStoryTreeSheet = false
        }
    }

    // MARK: - Choice Surface

    @ViewBuilder
    private func choiceLayer(
        question: SteinEdgeInfo.Question,
        choices: [SteinEdgeInfo.Choice]
    ) -> some View {
        let usesCanvasPositions = question.type == 2
            && choices.contains(where: { $0.x != nil && $0.y != nil })

        if usesCanvasPositions {
            canvasChoiceLayer(question: question, choices: choices)
        } else {
            stackedChoiceLayer(question: question, choices: choices)
        }
    }

    private func stackedChoiceLayer(
        question: SteinEdgeInfo.Question,
        choices: [SteinEdgeInfo.Choice]
    ) -> some View {
        ZStack(alignment: .bottom) {
            if controller.isAwaitingEndChoice {
                LinearGradient(
                    colors: [.clear, .black.opacity(0.45), .black.opacity(0.72)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .allowsHitTesting(false)
            }
            stackedChoiceContent(question: question, choices: choices)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.opacity)
    }

    private func stackedChoiceContent(
        question: SteinEdgeInfo.Question,
        choices: [SteinEdgeInfo.Choice]
    ) -> some View {
        VStack(spacing: isFullscreen ? 12 : 8) {
            questionHeader(question: question)
            choiceButtonsGroup(choices: choices)
        }
        .padding(.leading, layout.stackedLeadingPadding)
        .padding(.trailing, layout.stackedTrailingPadding)
        .padding(.bottom, layout.stackedBottomPadding)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: layout)
    }

    @ViewBuilder
    private func questionHeader(question: SteinEdgeInfo.Question) -> some View {
        let cleanTitle = question.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !cleanTitle.isEmpty || controller.isCountdownActive {
            HStack(spacing: 8) {
                if controller.isCountdownActive {
                    countdownRing
                }
                if !cleanTitle.isEmpty {
                    Text(verbatim: cleanTitle)
                        .font((isFullscreen ? Font.subheadline : Font.caption).weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75))
            .environment(\.colorScheme, .dark)
        }
    }

    @ViewBuilder
    private func choiceButtonsGroup(choices: [SteinEdgeInfo.Choice]) -> some View {
        let useGrid = choices.count >= 3 && !isPortraitImmersive
        if useGrid {
            let columns = [
                GridItem(.flexible(minimum: 110, maximum: 220), spacing: 10),
                GridItem(.flexible(minimum: 110, maximum: 220), spacing: 10),
            ]
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(choices) { choice in
                    choiceButton(choice, compact: !isFullscreen, maxCanvasWidth: nil)
                }
            }
            .frame(maxWidth: isFullscreen ? 460 : 340)
        } else {
            VStack(spacing: isFullscreen ? 10 : 7) {
                ForEach(choices) { choice in
                    choiceButton(choice, compact: !isFullscreen, maxCanvasWidth: nil)
                }
            }
            .frame(maxWidth: isPortraitImmersive ? 300 : (isFullscreen ? 360 : 280))
        }
    }

    // MARK: - Type 2 Canvas-Positioned Choices

    private func canvasChoiceLayer(
        question: SteinEdgeInfo.Question,
        choices: [SteinEdgeInfo.Choice]
    ) -> some View {
        GeometryReader { proxy in
            let fitted = PlayerDanmakuPicture.rect(
                in: proxy.size,
                scaleMode: player.scaleMode,
                resolution: player.videoResolution,
                isPortraitContent: player.isPortraitContent,
                portraitHint: player.danmakuPortraitHint
            )
            let canvasWidth = CGFloat(max(1, controller.currentEdge?.edges?.dimension?.width ?? 1920))
            let canvasHeight = CGFloat(max(1, controller.currentEdge?.edges?.dimension?.height ?? 1080))
            let maxButtonWidth = max(116, min(220, fitted.width * 0.44))
            ZStack {
                if fitted.width > 1, fitted.height > 1 {
                    ForEach(choices) { choice in
                        let point = canvasPosition(
                            for: choice,
                            in: fitted,
                            canvasWidth: canvasWidth,
                            canvasHeight: canvasHeight,
                            maxButtonWidth: maxButtonWidth
                        )
                        choiceButton(choice, compact: true, maxCanvasWidth: maxButtonWidth)
                            .position(x: point.x, y: point.y)
                    }
                    VStack {
                        questionHeader(question: question)
                            .padding(.top, max(12, fitted.minY + 14))
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                }
            }
        }
        .transition(.opacity)
    }

    private func canvasPosition(
        for choice: SteinEdgeInfo.Choice,
        in fitted: CGRect,
        canvasWidth: CGFloat,
        canvasHeight: CGFloat,
        maxButtonWidth: CGFloat
    ) -> CGPoint {
        let rawX = CGFloat(choice.x ?? Int(canvasWidth / 2))
        let rawY = CGFloat(choice.y ?? Int(canvasHeight * 0.72))
        let mappedX = fitted.minX + fitted.width * (rawX / canvasWidth)
        let mappedY = fitted.minY + fitted.height * (rawY / canvasHeight)
        let padX = min(maxButtonWidth * 0.5 + 8, fitted.width * 0.46)
        let padY = min(32, fitted.height * 0.16)
        return CGPoint(
            x: min(max(mappedX, fitted.minX + padX), fitted.maxX - padX),
            y: min(max(mappedY, fitted.minY + padY), fitted.maxY - padY)
        )
    }

    // MARK: - Choice Button & Countdown Ring

    private func choiceButton(
        _ choice: SteinEdgeInfo.Choice,
        compact: Bool,
        maxCanvasWidth: CGFloat?
    ) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            controller.selectChoice(choice)
        } label: {
            if let maxCanvasWidth {
                canvasChoiceButtonLabel(choice, maxWidth: maxCanvasWidth)
            } else {
                choiceButtonLabel(choice, compact: compact)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("player.interactiveChoice.\(choice.id)")
    }

    private func choiceButtonLabel(_ choice: SteinEdgeInfo.Choice, compact: Bool) -> some View {
        let isHighlighted = choice.isDefaultChoice && controller.isCountdownActive
        return HStack(spacing: 6) {
            Text(verbatim: choice.option)
                .font((compact ? Font.footnote : Font.subheadline).weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: compact ? 36 : 44)
        .padding(.horizontal, compact ? 14 : 18)
        .padding(.vertical, compact ? 7 : 9)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(
                    isHighlighted ? Color.biliAccent : Color.white.opacity(0.28),
                    lineWidth: isHighlighted ? 1.5 : 0.9
                )
        )
        .environment(\.colorScheme, .dark)
    }

    private func canvasChoiceButtonLabel(_ choice: SteinEdgeInfo.Choice, maxWidth: CGFloat) -> some View {
        let isHighlighted = choice.isDefaultChoice && controller.isCountdownActive
        return HStack(spacing: 0) {
            Text(verbatim: choice.option)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(minWidth: 72, maxWidth: maxWidth, minHeight: 36)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(
                    isHighlighted ? Color.biliAccent : Color.white.opacity(0.28),
                    lineWidth: isHighlighted ? 1.5 : 0.9
                )
        )
        .environment(\.colorScheme, .dark)
    }

    private var countdownRing: some View {
        let clamped = min(max(controller.countdownProgress, 0), 1)
        let remainingInt = max(0, Int(ceil(controller.countdownRemainingSeconds)))
        return ZStack {
            Circle()
                .stroke(Color.white.opacity(0.24), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: CGFloat(clamped))
                .stroke(Color.biliAccent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(verbatim: "\(remainingInt)")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
        }
        .frame(width: 24, height: 24)
    }

    // MARK: - Floating Story Tree Pill & Visible Variables

    private var topRightAccessoryStack: some View {
        VStack {
            HStack {
                Spacer()
                VStack(alignment: .trailing, spacing: 6) {
                    if showsStoryTreePill {
                        storyTreePillButton
                    }
                    if showsVisibleVariables {
                        visibleVariablesStack
                    }
                }
            }
            Spacer()
        }
        .padding(.top, layout.pillTopPadding)
        .padding(.trailing, layout.pillTrailingPadding)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: layout.pillTopPadding)
    }

    private var visibleVariablesStack: some View {
        VStack(alignment: .trailing, spacing: 4) {
            ForEach(controller.visibleVariables) { item in
                visibleVariableCapsule(item)
            }
        }
        .allowsHitTesting(false)
    }

    private func visibleVariableCapsule(
        _ item: InteractiveVideoController.VisibleVariable
    ) -> some View {
        HStack(spacing: 5) {
            Text(verbatim: item.name)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
            Text(verbatim: item.formattedValue)
                .font(.caption2.monospacedDigit().weight(.bold))
                .foregroundStyle(Color.biliAccent)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75))
        .environment(\.colorScheme, .dark)
    }

    private var storyTreePillButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            showStoryTreeSheet = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.caption.weight(.semibold))
                Text("Story Tree")
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75))
            .environment(\.colorScheme, .dark)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("player.storyTreeButton")
    }
}

// MARK: - Isolated Playback Progress Sync Probe

private struct InteractiveVideoPlaybackSyncProbe: View {
    let player: PlayerViewModel
    let ownerLease: PlayerOwnerLease?

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                syncProgress(mediaTime: player.mediaTime, isPlaying: player.isPlaying)
            }
            .onChange(of: player.mediaTime) { _, newTime in
                syncProgress(mediaTime: newTime, isPlaying: player.isPlaying)
            }
            .onChange(of: player.isPlaying) { _, newPlaying in
                syncProgress(mediaTime: player.mediaTime, isPlaying: newPlaying)
            }
    }

    private func syncProgress(mediaTime: TimeInterval, isPlaying: Bool) {
        guard InteractiveVideoController.shared.isActive(
            for: ownerLease,
            aid: player.currentAid
        ) else { return }
        InteractiveVideoController.shared.updatePlaybackProgress(
            mediaTime: mediaTime,
            duration: player.duration,
            isPlaying: isPlaying
        )
    }
}

// MARK: - Story Tree Sheet

private struct InteractiveStoryTreeSheet: View {
    let controller: InteractiveVideoController
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            storyTreeContent
                .navigationTitle("Story Tree")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            controller.restartFromRoot()
                            onDismiss()
                        } label: {
                            Label("Restart", systemImage: "arrow.counterclockwise")
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done", action: onDismiss)
                    }
                }
        }
    }

    @ViewBuilder
    private var storyTreeContent: some View {
        if controller.storyList.isEmpty {
            ContentUnavailableView(
                "No Story Nodes Yet",
                systemImage: "point.3.connected.trianglepath.dotted",
                description: Text("Choices you explore will appear here so you can jump back at any time.")
            )
        } else {
            List {
                ForEach(Array(controller.storyList.enumerated()), id: \.element.id) { index, node in
                    storyNodeRow(index: index, node: node)
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    private func storyNodeRow(index: Int, node: SteinEdgeInfo.StoryNode) -> some View {
        let isCurrent = controller.isCurrentStoryNode(node)
        return Button {
            if !isCurrent {
                controller.jumpToStoryNode(node)
            }
            onDismiss()
        } label: {
            storyNodeRowLabel(index: index, node: node, isCurrent: isCurrent)
        }
        .buttonStyle(.plain)
    }

    private func storyNodeRowLabel(
        index: Int,
        node: SteinEdgeInfo.StoryNode,
        isCurrent: Bool
    ) -> some View {
        HStack(spacing: 12) {
            nodeBadge(index: index, isCurrent: isCurrent)
            if let cover = node.cover, !cover.isEmpty {
                CoverImage(
                    urlString: cover,
                    displaySize: CGSize(width: 64, height: 36),
                    contentMode: .fill,
                    requestsServerCrop: true,
                    fillsOfferedBox: true
                )
                .frame(width: 64, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: node.title.isEmpty ? String(localized: "Node \(index + 1)") : node.title)
                    .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                if isCurrent {
                    Text("Current")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.biliAccent)
                }
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }

    private func nodeBadge(index: Int, isCurrent: Bool) -> some View {
        Text(verbatim: "\(index + 1)")
            .font(.caption.weight(.bold))
            .monospacedDigit()
            .foregroundStyle(isCurrent ? .white : .secondary)
            .frame(width: 24, height: 24)
            .background(
                isCurrent ? Color.biliAccent : Color.secondary.opacity(0.16),
                in: Circle()
            )
    }
}

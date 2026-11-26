import Observation
import SwiftUI
import UIKit

struct HitDanmakuBullet: Equatable, Sendable {
    let elem: DanmakuElem
    let displayText: String
    let anchorRectInOverlay: CGRect
}

enum DanmakuReportReason: Int, CaseIterable, Identifiable, Sendable {
    case spoiler = 8
    case spamAd = 6
    case abuse = 4
    case offTopic = 10

    var id: Int { rawValue }

    var titleKey: LocalizedStringKey {
        switch self {
        case .spoiler: "Spoiler"
        case .spamAd: "Spam / Ad"
        case .abuse: "Abuse"
        case .offTopic: "Off-topic"
        }
    }
}

@MainActor
@Observable
final class DanmakuTapCoordinator {
    static let shared = DanmakuTapCoordinator()

    private struct WeakRenderer {
        weak var value: DanmakuRenderController?
    }

    var hasActiveSelection: Bool { selectedBullet != nil }
    private(set) var selectedBullet: HitDanmakuBullet?
    private(set) var selectedCid: Int?
    private(set) var selectedMode: PlayerMode = .vod
    private(set) var isLiked = false
    private(set) var isSubmittingLike = false
    private(set) var isSubmittingReport = false
    private(set) var toastMessage: String?
    private(set) var toastIsError = false

    @ObservationIgnored private var renderers: [WeakRenderer] = []
    @ObservationIgnored private weak var selectionRenderer: DanmakuRenderController?
    @ObservationIgnored private weak var boundPlayer: PlayerViewModel?
    @ObservationIgnored private var boundOwnerLease: PlayerOwnerLease?
    @ObservationIgnored private var pausedPlaybackForSelection = false
    @ObservationIgnored private var likedIdentityKeys: Set<String> = []
    @ObservationIgnored private var likedSessionGeneration: UUID = AuthManager.shared.sessionGeneration
    @ObservationIgnored private var autoDismissTask: Task<Void, Never>?
    @ObservationIgnored private var toastClearTask: Task<Void, Never>?

    static func hasValidServerDanmakuID(_ elem: DanmakuElem) -> Bool {
        guard let rawKey = elem.identityKey?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawKey.isEmpty else {
            return false
        }
        if elem.id > 0 { return true }
        let trimmedIdStr = elem.idStr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedIdStr.isEmpty else { return false }
        return rawKey.allSatisfy(\.isNumber) && rawKey.contains(where: { $0 != "0" })
    }

    var canLikeSelected: Bool {
        guard let bullet = selectedBullet, selectedMode == .vod, selectedCid != nil else {
            return false
        }
        return Self.hasValidServerDanmakuID(bullet.elem)
    }

    var canBlockSenderSelected: Bool {
        guard let bullet = selectedBullet else { return false }
        return !bullet.elem.midHash.isEmpty && !bullet.elem.isSelfSent
    }

    var canReportSelected: Bool {
        guard let bullet = selectedBullet, selectedMode == .vod, selectedCid != nil else {
            return false
        }
        return Self.hasValidServerDanmakuID(bullet.elem) && !bullet.elem.isSelfSent
    }

    func syncLikedSession(for generation: UUID = AuthManager.shared.sessionGeneration) {
        guard generation != likedSessionGeneration else { return }
        likedSessionGeneration = generation
        likedIdentityKeys.removeAll()
        isLiked = false
    }

    func recordLikedIdentityKeyForTesting(_ key: String) {
        likedIdentityKeys.insert(key)
    }

    func hasLikedIdentityKey(_ key: String) -> Bool {
        likedIdentityKeys.contains(key)
    }

    func cancelAutoDismiss() {
        autoDismissTask?.cancel()
        autoDismissTask = nil
    }

    func attachRenderer(_ renderer: DanmakuRenderController) {
        renderers.removeAll { $0.value == nil || $0.value === renderer }
        renderers.append(WeakRenderer(value: renderer))
    }

    func detachRenderer(_ renderer: DanmakuRenderController) {
        renderers.removeAll { $0.value == nil || $0.value === renderer }
        if selectionRenderer === renderer {
            dismiss(allowPlaybackResume: false)
        }
    }

    func dismissIfBound(to renderer: DanmakuRenderController, allowPlaybackResume: Bool = false) {
        if selectionRenderer === renderer {
            dismiss(allowPlaybackResume: allowPlaybackResume)
        }
    }

    func hitTestCandidate(at pointInDanmakuOverlay: CGPoint) -> HitDanmakuBullet? {
        guard let renderer = activeRenderer() else { return nil }
        return renderer.hitTestBullet(at: pointInDanmakuOverlay)
    }

    func presentCandidate(
        _ candidate: HitDanmakuBullet,
        cid: Int?,
        mode: PlayerMode,
        player: PlayerViewModel
    ) {
        syncLikedSession()
        cancelAutoDismiss()

        let samePlayer = boundPlayer === player && selectedBullet != nil
        if !samePlayer, let previousPlayer = boundPlayer {
            let shouldResumePrevious = pausedPlaybackForSelection
            let previousLease = boundOwnerLease
            pausedPlaybackForSelection = false
            boundOwnerLease = nil
            previousPlayer.setDanmakuPopoverHold(false)
            let ownerMatches = previousLease.map { previousPlayer.isCurrentOwner($0) } ?? true
            if shouldResumePrevious,
               ownerMatches,
               !previousPlayer.isPlaying,
               !previousPlayer.isPausedForRouteDeparture {
                previousPlayer.play()
            }
        }

        let renderer = activeRenderer()
        player.setDanmakuPopoverHold(true)
        if !samePlayer, mode.isSeekable, player.isPlaying {
            player.pause()
            pausedPlaybackForSelection = true
        }

        let resolvedCandidate: HitDanmakuBullet
        if let identityKey = candidate.elem.identityKey,
           let refreshedRect = renderer?.currentHitRect(forIdentityKey: identityKey) {
            resolvedCandidate = HitDanmakuBullet(
                elem: candidate.elem,
                displayText: candidate.displayText,
                anchorRectInOverlay: refreshedRect
            )
        } else {
            resolvedCandidate = candidate
        }

        selectedBullet = resolvedCandidate
        selectedCid = cid
        selectedMode = mode
        boundPlayer = player
        boundOwnerLease = player.currentOwnerLease
        selectionRenderer = renderer
        isSubmittingLike = false
        isSubmittingReport = false
        isLiked = resolvedCandidate.elem.identityKey.map { likedIdentityKeys.contains($0) } ?? false
    }

    func dismiss(allowPlaybackResume: Bool = true) {
        cancelAutoDismiss()
        guard selectedBullet != nil || boundPlayer != nil || pausedPlaybackForSelection else {
            return
        }
        let player = boundPlayer
        let ownerLease = boundOwnerLease
        let shouldResume = pausedPlaybackForSelection
        selectedBullet = nil
        selectedCid = nil
        selectionRenderer = nil
        boundPlayer = nil
        boundOwnerLease = nil
        pausedPlaybackForSelection = false
        isSubmittingLike = false
        isSubmittingReport = false

        if let player {
            player.setDanmakuPopoverHold(false)
            let ownerMatches = ownerLease.map { player.isCurrentOwner($0) } ?? true
            if allowPlaybackResume,
               shouldResume,
               ownerMatches,
               !player.isPlaying,
               !player.isPausedForRouteDeparture {
                player.play()
            }
        }
    }

    func performLike() {
        syncLikedSession()
        guard let bullet = selectedBullet,
              let cid = selectedCid,
              selectedMode == .vod,
              Self.hasValidServerDanmakuID(bullet.elem),
              let dmid = bullet.elem.identityKey,
              !isSubmittingLike else {
            return
        }
        guard AuthManager.shared.isLoggedIn else {
            showToast(String(localized: "Login required"), isError: true)
            return
        }

        let targetLike = !isLiked
        let targetBullet = bullet
        let expectedSession = AuthManager.shared.sessionGeneration
        isSubmittingLike = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await DanmakuAPI.likeDanmaku(cid: cid, dmid: dmid, like: targetLike)
                guard AuthManager.shared.sessionGeneration == expectedSession else {
                    self.syncLikedSession()
                    self.isSubmittingLike = false
                    return
                }
                if targetLike {
                    self.likedIdentityKeys.insert(dmid)
                } else {
                    self.likedIdentityKeys.remove(dmid)
                }
                if self.selectedBullet == targetBullet {
                    self.isLiked = targetLike
                    self.isSubmittingLike = false
                    if targetLike {
                        self.scheduleAutoDismiss(after: .milliseconds(650))
                    }
                }
                self.showToast(
                    targetLike ? String(localized: "Liked +1") : String(localized: "Like removed")
                )
            } catch let error as BiliError {
                if self.selectedBullet == targetBullet {
                    self.isSubmittingLike = false
                }
                switch error {
                case .apiError(let code, _) where code == 65006:
                    if AuthManager.shared.sessionGeneration == expectedSession {
                        self.likedIdentityKeys.insert(dmid)
                        if self.selectedBullet == targetBullet {
                            self.isLiked = true
                            self.scheduleAutoDismiss(after: .milliseconds(650))
                        }
                    }
                    self.showToast(String(localized: "Already liked"))
                case .authRequired:
                    self.showToast(String(localized: "Login required"), isError: true)
                default:
                    self.showToast(error.localizedDescription, isError: true)
                }
            } catch {
                if self.selectedBullet == targetBullet {
                    self.isSubmittingLike = false
                }
                self.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func performCopy() {
        cancelAutoDismiss()
        guard let bullet = selectedBullet else { return }
        UIPasteboard.general.string = bullet.displayText
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showToast(String(localized: "Copied"))
        dismiss()
    }

    func performBlockSender() {
        cancelAutoDismiss()
        guard let bullet = selectedBullet,
              !bullet.elem.midHash.isEmpty,
              !bullet.elem.isSelfSent else {
            return
        }
        let midHash = bullet.elem.midHash
        DanmakuRenderPreferences.addBlockedSenderHash(midHash)
        pruneAllRenderers { elem in
            elem.midHash.caseInsensitiveCompare(midHash) == .orderedSame
        }
        if AuthManager.shared.isLoggedIn {
            Task {
                _ = try? await DanmakuAPI.addUserFilter(type: .userHash, filter: midHash)
            }
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        showToast(String(localized: "Sender blocked"))
        dismiss()
    }

    func performBlockText() {
        cancelAutoDismiss()
        guard let bullet = selectedBullet else { return }
        let trimmed = bullet.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        DanmakuRenderPreferences.addBlockedKeyword(trimmed)
        pruneMatchingKeyword(trimmed)
        if AuthManager.shared.isLoggedIn {
            Task {
                _ = try? await DanmakuAPI.addUserFilter(type: .keyword, filter: trimmed)
            }
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        showToast(String(localized: "Danmaku text blocked"))
        dismiss()
    }

    func pruneMatchingKeyword(_ keyword: String) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let needle = trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        pruneAllRenderers { elem in
            let candidateText: String
            if elem.renderKind == .advanced, let script = DanmakuAdvancedScript.parse(elem.content) {
                candidateText = script.text
            } else {
                candidateText = elem.content
            }
            return candidateText
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .contains(needle)
        }
    }

    func performReport(reason: DanmakuReportReason) {
        cancelAutoDismiss()
        guard let bullet = selectedBullet,
              let cid = selectedCid,
              selectedMode == .vod,
              Self.hasValidServerDanmakuID(bullet.elem),
              let dmid = bullet.elem.identityKey,
              !bullet.elem.isSelfSent,
              !isSubmittingReport else {
            return
        }
        guard AuthManager.shared.isLoggedIn else {
            showToast(String(localized: "Login required"), isError: true)
            return
        }

        let targetBullet = bullet
        isSubmittingReport = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await DanmakuAPI.reportDanmaku(cid: cid, dmid: dmid, reason: reason.rawValue)
                if self.selectedBullet == targetBullet {
                    self.isSubmittingReport = false
                    self.dismiss()
                }
                self.showToast(String(localized: "Report submitted"))
            } catch let error as BiliError {
                if self.selectedBullet == targetBullet {
                    self.isSubmittingReport = false
                }
                switch error {
                case .authRequired:
                    self.showToast(String(localized: "Login required"), isError: true)
                default:
                    self.showToast(error.localizedDescription, isError: true)
                }
            } catch {
                if self.selectedBullet == targetBullet {
                    self.isSubmittingReport = false
                }
                self.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    private func activeRenderer() -> DanmakuRenderController? {
        renderers.removeAll { $0.value == nil }
        if let mounted = renderers.reversed().first(where: {
            guard let renderer = $0.value else { return false }
            return renderer.container.superlayer != nil
                && renderer.container.bounds.width > 0
                && renderer.container.bounds.height > 0
        })?.value {
            return mounted
        }
        return renderers.last?.value
    }

    private func pruneAllRenderers(_ predicate: (DanmakuElem) -> Bool) {
        renderers.removeAll { $0.value == nil }
        for entry in renderers {
            entry.value?.removeMatching(predicate)
        }
    }

    private func showToast(_ message: String, isError: Bool = false) {
        toastClearTask?.cancel()
        toastMessage = message
        toastIsError = isError
        toastClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                self.toastMessage = nil
                self.toastIsError = false
            }
        }
    }

    private func scheduleAutoDismiss(after delay: Duration) {
        autoDismissTask?.cancel()
        autoDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.dismiss()
        }
    }
}

struct PlayerDanmakuTapOverlay: View {
    let player: PlayerViewModel
    let chromeInsets: PlayerChromeInsets
    let topSafeInset: CGFloat
    let isFullscreen: Bool
    let isPortraitImmersive: Bool

    private var coordinator: DanmakuTapCoordinator { .shared }
    @State private var measuredCardSize = CGSize(width: 296, height: 96)

    init(
        player: PlayerViewModel,
        chromeInsets: PlayerChromeInsets,
        topSafeInset: CGFloat = 0,
        isFullscreen: Bool = false,
        isPortraitImmersive: Bool = false
    ) {
        self.player = player
        self.chromeInsets = chromeInsets
        self.topSafeInset = topSafeInset
        self.isFullscreen = isFullscreen
        self.isPortraitImmersive = isPortraitImmersive
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let bullet = coordinator.selectedBullet {
                    activePopoverLayer(for: bullet, in: proxy.size)
                }
                if let message = coordinator.toastMessage {
                    toastLayer(message: message, isError: coordinator.toastIsError, in: proxy.size)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .allowsHitTesting(coordinator.hasActiveSelection)
    }

    @ViewBuilder
    private func activePopoverLayer(for bullet: HitDanmakuBullet, in size: CGSize) -> some View {
        let topOffset = max(0, topSafeInset)
        let anchorInStage = bullet.anchorRectInOverlay.offsetBy(dx: 0, dy: topOffset)
        let compact = size.height < 260
        let cardWidth = Self.cardWidth(viewportWidth: size.width, chromeInsets: chromeInsets)
        let cardHeight = max(compact ? 84 : 92, measuredCardSize.height)
        let center = Self.popoverCenter(
            anchorRectInStage: anchorInStage,
            cardSize: CGSize(width: cardWidth, height: cardHeight),
            viewportSize: size,
            chromeInsets: chromeInsets,
            showsControls: player.showControls,
            isFullscreen: isFullscreen,
            isPortraitImmersive: isPortraitImmersive
        )

        dismissScrim
        bulletHighlight(anchorInStage)
        DanmakuActionPopoverCard(
            bullet: bullet,
            coordinator: coordinator,
            width: cardWidth,
            compact: compact
        )
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { newSize in
            if newSize.width > 1, newSize.height > 1 {
                measuredCardSize = newSize
            }
        }
        .position(x: center.x, y: center.y)
        .transition(.scale(scale: 0.94).combined(with: .opacity))
    }

    private var dismissScrim: some View {
        Color.black.opacity(0.001)
            .contentShape(Rectangle())
            .onTapGesture {
                coordinator.dismiss()
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(Text("Dismiss danmaku actions"))
    }

    private func bulletHighlight(_ rect: CGRect) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(Color.biliAccent.opacity(0.85), lineWidth: 1.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.biliAccent.opacity(0.14))
            )
            .frame(width: max(20, rect.width + 8), height: max(18, rect.height + 6))
            .position(x: rect.midX, y: rect.midY)
            .allowsHitTesting(false)
    }

    private func toastLayer(message: String, isError: Bool, in size: CGSize) -> some View {
        let baseBottom: CGFloat
        if isPortraitImmersive {
            baseBottom = chromeInsets.bottom + 94
        } else if player.showControls {
            baseBottom = chromeInsets.bottom + (isFullscreen ? 88 : 58)
        } else {
            baseBottom = max(18, chromeInsets.bottom + 18)
        }
        let maxPadding = max(16, size.height * 0.42)
        return VStack {
            Spacer()
            DanmakuActionToastPill(message: message, isError: isError)
                .padding(.bottom, min(baseBottom, maxPadding))
        }
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    // Retained for legacy Track8DanmakuInteractionTests compatibility; runtime uses explicit topSafeInset.
    static func overlayTopOffset(
        viewportSize: CGSize,
        mode: PlayerMode,
        chromeInsets: PlayerChromeInsets
    ) -> CGFloat {
        let isPortraitViewport = viewportSize.height > viewportSize.width
        return (isPortraitViewport && mode != .live) ? max(0, chromeInsets.top) : 0
    }

    static func cardWidth(
        viewportWidth: CGFloat,
        chromeInsets: PlayerChromeInsets
    ) -> CGFloat {
        let sideMargin = max(12, chromeInsets.horizontal + 12)
        let available = max(180, viewportWidth - sideMargin * 2)
        return min(316, available)
    }

    static func popoverCenter(
        anchorRectInStage: CGRect,
        cardSize: CGSize,
        viewportSize: CGSize,
        chromeInsets: PlayerChromeInsets,
        showsControls: Bool = false,
        isFullscreen: Bool = false,
        isPortraitImmersive: Bool = false
    ) -> CGPoint {
        let isCompactHeight = viewportSize.height < 260
        let edgePad: CGFloat = isCompactHeight ? 8 : 12
        let sideMargin = max(edgePad, chromeInsets.horizontal + edgePad)

        let topControlsReserve: CGFloat
        if isPortraitImmersive {
            topControlsReserve = 52
        } else if showsControls {
            topControlsReserve = isFullscreen ? 54 : (isCompactHeight ? 38 : 46)
        } else {
            topControlsReserve = 0
        }

        let bottomControlsReserve: CGFloat
        if isPortraitImmersive {
            bottomControlsReserve = 108
        } else if showsControls {
            bottomControlsReserve = isFullscreen ? 86 : (isCompactHeight ? 48 : 58)
        } else {
            bottomControlsReserve = isCompactHeight ? 10 : 0
        }

        let topSafe = max(edgePad, chromeInsets.top + edgePad) + topControlsReserve
        let bottomSafe = max(edgePad, chromeInsets.bottom + edgePad) + bottomControlsReserve
        let gap: CGFloat = isCompactHeight ? 6 : 10

        let halfW = cardSize.width / 2
        let halfH = cardSize.height / 2

        let minX = sideMargin + halfW
        let maxX = max(minX, viewportSize.width - sideMargin - halfW)
        let clampedX = min(maxX, max(minX, anchorRectInStage.midX))

        let clampedMaxY = max(halfH + 4, viewportSize.height - bottomSafe - halfH)
        let clampedMinY = min(clampedMaxY, topSafe + halfH)

        let preferredAboveY = anchorRectInStage.minY - gap - halfH
        let preferredBelowY = anchorRectInStage.maxY + gap + halfH
        let targetY: CGFloat
        if preferredAboveY >= clampedMinY, preferredAboveY <= clampedMaxY {
            targetY = preferredAboveY
        } else if preferredBelowY <= clampedMaxY, preferredBelowY >= clampedMinY {
            targetY = preferredBelowY
        } else {
            let aboveOverlap = max(0, (clampedMinY + halfH) - anchorRectInStage.minY)
            let belowOverlap = max(0, anchorRectInStage.maxY - (clampedMaxY - halfH))
            targetY = aboveOverlap <= belowOverlap ? clampedMinY : clampedMaxY
        }

        return CGPoint(x: clampedX, y: min(clampedMaxY, max(clampedMinY, targetY)))
    }
}

private struct DanmakuActionPopoverCard: View {
    let bullet: HitDanmakuBullet
    let coordinator: DanmakuTapCoordinator
    let width: CGFloat
    var compact: Bool = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: AppRadius.panel, style: .continuous)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 6) {
            previewHeader
            actionsRow
        }
        .padding(.horizontal, 12)
        .padding(.vertical, compact ? 6 : 8)
        .frame(width: width)
        .clipShape(shape)
        .appGlass(in: shape, interactive: true)
        .environment(\.colorScheme, .dark)
    }

    private var previewHeader: some View {
        HStack(alignment: .top, spacing: 6) {
            Text(verbatim: bullet.displayText)
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(2)
                .truncationMode(.tail)
                .padding(.top, 4)
            Spacer(minLength: 4)
            closeButton
        }
    }

    private var closeButton: some View {
        Button {
            coordinator.dismiss()
        } label: {
            Image(systemName: "xmark")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white.opacity(0.76))
                .frame(width: 24, height: 24)
                .background(Color.white.opacity(0.10), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(-10)
        .accessibilityLabel(Text("Close"))
    }

    private var actionsRow: some View {
        HStack(spacing: 6) {
            likeButton
            copyButton
            blockSenderButton
            moreMenu
        }
    }

    private var likeButton: some View {
        DanmakuActionChipButton(
            title: coordinator.isLiked ? "Liked" : "+1",
            symbol: coordinator.isLiked ? "hand.thumbsup.fill" : "hand.thumbsup",
            highlighted: coordinator.isLiked,
            disabled: !coordinator.canLikeSelected || coordinator.isSubmittingLike,
            action: coordinator.performLike
        )
    }

    private var copyButton: some View {
        DanmakuActionChipButton(
            title: "Copy",
            symbol: "doc.on.doc",
            highlighted: false,
            disabled: false,
            action: coordinator.performCopy
        )
    }

    private var blockSenderButton: some View {
        DanmakuActionChipButton(
            title: "Block Sender",
            symbol: "person.slash",
            highlighted: false,
            disabled: !coordinator.canBlockSenderSelected,
            action: coordinator.performBlockSender
        )
    }

    private var moreMenu: some View {
        Menu {
            Button {
                coordinator.performBlockText()
            } label: {
                Label("Block This Danmaku Text", systemImage: "nosign")
            }

            if coordinator.canReportSelected {
                Menu {
                    ForEach(DanmakuReportReason.allCases) { reason in
                        Button {
                            coordinator.performReport(reason: reason)
                        } label: {
                            Text(reason.titleKey)
                        }
                    }
                } label: {
                    Label("Report", systemImage: "exclamationmark.bubble")
                }
            }
        } label: {
            moreMenuLabel
        }
        .simultaneousGesture(
            TapGesture().onEnded {
                coordinator.cancelAutoDismiss()
            }
        )
        .accessibilityLabel(Text("More actions"))
    }

    private var moreMenuLabel: some View {
        Image(systemName: "ellipsis")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white.opacity(0.90))
            .frame(width: 36, height: 34)
            .background(Color.white.opacity(0.12), in: Capsule())
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}

private struct DanmakuActionChipButton: View {
    let title: LocalizedStringKey
    let symbol: String
    let highlighted: Bool
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            chipLabel
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.38 : 1)
    }

    private var chipLabel: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.caption2.weight(.semibold))
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .foregroundStyle(highlighted ? Color.white : Color.white.opacity(0.92))
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 34)
        .background(chipFill, in: Capsule())
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private var chipFill: Color {
        highlighted ? Color.biliAccent : Color.white.opacity(0.12)
    }
}

private struct DanmakuActionToastPill: View {
    let message: String
    let isError: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(isError ? Color.orange : Color.biliAccent)
            Text(verbatim: message)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .appGlass(in: Capsule())
        .environment(\.colorScheme, .dark)
    }
}

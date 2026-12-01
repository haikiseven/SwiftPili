import Foundation
import Testing
import UIKit
@testable import SwiftPili

@Suite("Track 11: Hardware Keyboard Shortcuts & Download Live Activities")
struct Track11KeyboardAndLiveActivityTests {

    // MARK: - MuteAuthority

    @Test("MuteAuthority .userMute composes orthogonally with .sponsorSegment and .seekTravel")
    func muteAuthorityUserMuteOrthogonality() {
        var authority = MuteAuthority()
        #expect(!authority.isMuted)
        #expect(!authority.holds(.userMute))

        // User mutes playback
        #expect(authority.set(.userMute, active: true) == true)
        #expect(authority.isMuted)
        #expect(authority.holds(.userMute))

        // Seek travel activates and releases while user mute stays active
        #expect(authority.set(.seekTravel, active: true) == nil)
        #expect(authority.set(.seekTravel, active: false) == nil)
        #expect(authority.isMuted)
        #expect(authority.holds(.userMute))

        // Sponsor segment activates while user unmutes -> remains muted until sponsor ends
        #expect(authority.set(.sponsorSegment, active: true) == nil)
        #expect(authority.set(.userMute, active: false) == nil)
        #expect(authority.isMuted)
        #expect(!authority.holds(.userMute))
        #expect(authority.holds(.sponsorSegment))

        // Sponsor ends -> audio unmutes
        #expect(authority.set(.sponsorSegment, active: false) == false)
        #expect(!authority.isMuted)
        #expect(authority.reasonsDescription == "none")

        // Teardown releaseAll clears userMute as well
        #expect(authority.set(.userMute, active: true) == true)
        #expect(authority.releaseAll() == false)
        #expect(!authority.isMuted)
    }

    // MARK: - PlayerKeyboardShortcutPolicy

    @Test("Text input responder detection identifies text inputs and ignores non-text views")
    @MainActor
    func textInputResponderDetection() {
        let textField = UITextField()
        let textView = UITextView()
        let searchBar = UISearchBar()
        let nestedSubview = UIView()
        textField.addSubview(nestedSubview)

        let plainView = UIView()
        let button = UIButton()
        let controller = UIViewController()

        #expect(PlayerKeyboardShortcutPolicy.isTextInputResponder(textField))
        #expect(PlayerKeyboardShortcutPolicy.isTextInputResponder(textView))
        #expect(PlayerKeyboardShortcutPolicy.isTextInputResponder(searchBar))
        #expect(PlayerKeyboardShortcutPolicy.isTextInputResponder(nestedSubview))
        #expect(!PlayerKeyboardShortcutPolicy.isTextInputResponder(plainView))
        #expect(!PlayerKeyboardShortcutPolicy.isTextInputResponder(button))
        #expect(!PlayerKeyboardShortcutPolicy.isTextInputResponder(controller))
        #expect(!PlayerKeyboardShortcutPolicy.isTextInputResponder(nil))
    }

    @Test("Seek target clamps to [0, duration] and blocks non-seekable streams")
    func keyboardSeekClamping() {
        #expect(
            PlayerKeyboardShortcutPolicy.clampedSeekTarget(
                currentTime: 5, delta: -10, duration: 120, isSeekable: true
            ) == 0
        )
        #expect(
            PlayerKeyboardShortcutPolicy.clampedSeekTarget(
                currentTime: 115, delta: 10, duration: 120, isSeekable: true
            ) == 120
        )
        #expect(
            PlayerKeyboardShortcutPolicy.clampedSeekTarget(
                currentTime: 42, delta: 10, duration: 120, isSeekable: true
            ) == 52
        )
        #expect(
            PlayerKeyboardShortcutPolicy.clampedSeekTarget(
                currentTime: 42, delta: 10, duration: 120, isSeekable: false
            ) == nil
        )
        #expect(
            PlayerKeyboardShortcutPolicy.clampedSeekTarget(
                currentTime: 0, delta: 10, duration: 0, isSeekable: true
            ) == nil
        )
    }

    @Test("Playback rate stepping walks [0.5, 0.75, 1.0, 1.25, 1.5, 2.0] and respects live mode")
    func keyboardPlaybackRateStepping() {
        #expect(
            PlayerKeyboardShortcutPolicy.steppedPlaybackRate(
                from: 1.0, deltaSteps: 1, supportsPlaybackRate: true
            ) == 1.25
        )
        #expect(
            PlayerKeyboardShortcutPolicy.steppedPlaybackRate(
                from: 1.25, deltaSteps: 1, supportsPlaybackRate: true
            ) == 1.5
        )
        #expect(
            PlayerKeyboardShortcutPolicy.steppedPlaybackRate(
                from: 2.0, deltaSteps: 1, supportsPlaybackRate: true
            ) == 2.0
        )
        #expect(
            PlayerKeyboardShortcutPolicy.steppedPlaybackRate(
                from: 1.0, deltaSteps: -1, supportsPlaybackRate: true
            ) == 0.75
        )
        #expect(
            PlayerKeyboardShortcutPolicy.steppedPlaybackRate(
                from: 0.5, deltaSteps: -1, supportsPlaybackRate: true
            ) == 0.5
        )
        #expect(
            PlayerKeyboardShortcutPolicy.steppedPlaybackRate(
                from: 1.1, deltaSteps: 1, supportsPlaybackRate: true
            ) == 1.25
        )
        #expect(
            PlayerKeyboardShortcutPolicy.steppedPlaybackRate(
                from: 1.1, deltaSteps: -1, supportsPlaybackRate: true
            ) == 1.0
        )
        #expect(
            PlayerKeyboardShortcutPolicy.steppedPlaybackRate(
                from: 1.0, deltaSteps: 1, supportsPlaybackRate: false
            ) == nil
        )
    }

    @Test("Volume clamping and Escape priority order follow specification")
    func volumeAndEscapePriority() {
        #expect(PlayerKeyboardShortcutPolicy.clampedVolume(current: 0.98, delta: 0.0625) == 1.0)
        #expect(PlayerKeyboardShortcutPolicy.clampedVolume(current: 0.02, delta: -0.0625) == 0.0)
        #expect(
            abs(PlayerKeyboardShortcutPolicy.clampedVolume(current: 0.5, delta: 0.0625) - 0.5625) < 0.0001
        )

        #expect(
            PlayerKeyboardShortcutPolicy.escapeAction(
                hasActiveTextInput: true, isFullscreen: true, isInlinePortraitImmersive: true
            ) == .resignTextInput
        )
        #expect(
            PlayerKeyboardShortcutPolicy.escapeAction(
                hasActiveTextInput: false, isFullscreen: true, isInlinePortraitImmersive: true
            ) == .exitFullscreen
        )
        #expect(
            PlayerKeyboardShortcutPolicy.escapeAction(
                hasActiveTextInput: false, isFullscreen: false, isInlinePortraitImmersive: true
            ) == .collapsePortraitImmersive
        )
        #expect(
            PlayerKeyboardShortcutPolicy.escapeAction(
                hasActiveTextInput: false, isFullscreen: false, isInlinePortraitImmersive: false
            ) == .navigateBack
        )
    }

    // MARK: - BiliURLParser Deep Links

    @Test("BiliURLParser routes bilibili://downloads and swiftpili://downloads to .downloads")
    func urlParserDownloadsRouting() throws {
        let biliURL = try #require(URL(string: "bilibili://downloads"))
        let biliSingularURL = try #require(URL(string: "bilibili://download"))
        let swiftPiliURL = try #require(URL(string: "swiftpili://downloads"))
        let unknownSwiftPiliURL = try #require(URL(string: "swiftpili://unknown"))

        #expect(BiliURLParser.parse(biliURL) == .downloads)
        #expect(BiliURLParser.parse(biliSingularURL) == .downloads)
        #expect(BiliURLParser.parse(swiftPiliURL) == .downloads)
        #expect(BiliURLParser.parse(unknownSwiftPiliURL) == nil)
    }

    // MARK: - DownloadActivityState & Live Activity Policy

    @MainActor
    private static func makeActiveDownload(
        id: String,
        title: String,
        qualityLabel: String = "1080P",
        bytesTransferred: Int64,
        expectedBytes: Int64?,
        fraction: Double? = nil,
        speed: Double? = nil,
        phase: DownloadManager.ActiveDownload.Phase
    ) -> DownloadManager.ActiveDownload {
        DownloadManager.ActiveDownload(
            id: id,
            aid: 1,
            bvid: id,
            cid: 1,
            title: title,
            coverURL: "",
            ownerName: "UP",
            durationSeconds: 120,
            qualityCode: 80,
            qualityLabel: qualityLabel,
            bytesTransferred: bytesTransferred,
            expectedBytes: expectedBytes,
            fraction: fraction,
            speedBytesPerSecond: speed,
            fractionIsEstimated: false,
            phase: phase
        )
    }

    @Test("DownloadActivityState maintains monotonic byte-weighted progress across item completion")
    @MainActor
    func downloadActivityStateMonotonicBatchProgress() {
        let state = DownloadActivityState()

        let itemA = Self.makeActiveDownload(
            id: "BV1A_1",
            title: "Episode 1",
            bytesTransferred: 50_000_000,
            expectedBytes: 100_000_000,
            fraction: 0.5,
            speed: 8_000_000,
            phase: .downloadingVideo
        )
        let itemB = Self.makeActiveDownload(
            id: "BV1B_1",
            title: "Episode 2",
            bytesTransferred: 0,
            expectedBytes: 300_000_000,
            fraction: 0,
            speed: nil,
            phase: .queued
        )

        state.active = [itemA, itemB]
        #expect(state.batchTotalCount == 2)
        #expect(state.completedCount == 0)
        #expect(state.activeCount == 2)
        #expect(abs(state.overallProgress - 0.125) < 0.0001)
        #expect(state.totalSpeedBytesPerSecond == 8_000_000)
        #expect(state.leadTitle == "Episode 1")
        #expect(state.batchStatus == .downloading)

        // Item A reaches 100% then finishes and leaves `active`
        var itemADone = itemA
        itemADone.bytesTransferred = 100_000_000
        itemADone.fraction = 1.0
        state.active = [itemADone, itemB]
        #expect(abs(state.overallProgress - 0.25) < 0.0001)

        state.markCompleted(id: "BV1A_1", finalBytes: 100_000_000)
        #expect(state.batchTotalCount == 2)
        #expect(state.completedCount == 1)
        #expect(state.activeCount == 1)
        #expect(abs(state.overallProgress - 0.25) < 0.0001)
        #expect(state.leadTitle == "Episode 2")
        #expect(state.batchStatus == .downloading)

        // Item B advances to 50% (150MB / 300MB) -> (100 + 150) / 400 = 0.625
        var itemBHalf = itemB
        itemBHalf.bytesTransferred = 150_000_000
        itemBHalf.fraction = 0.5
        itemBHalf.speedBytesPerSecond = 12_000_000
        itemBHalf.phase = .downloadingVideo
        state.active = [itemBHalf]
        #expect(abs(state.overallProgress - 0.625) < 0.0001)
        #expect(state.totalSpeedBytesPerSecond == 12_000_000)

        // Item B finishes -> batch reaches 100% completed
        state.markCompleted(id: "BV1B_1", finalBytes: 300_000_000)
        #expect(state.batchTotalCount == 2)
        #expect(state.completedCount == 2)
        #expect(state.activeCount == 0)
        #expect(state.overallProgress == 1.0)
        #expect(state.batchStatus == .completed)

        // Starting a fresh batch resets previous completed batch counters
        let itemC = Self.makeActiveDownload(
            id: "BV1C_1",
            title: "New Batch Video",
            bytesTransferred: 10_000_000,
            expectedBytes: 100_000_000,
            fraction: 0.1,
            speed: 5_000_000,
            phase: .downloadingVideo
        )
        state.active = [itemC]
        #expect(state.batchTotalCount == 1)
        #expect(state.completedCount == 0)
        #expect(state.activeCount == 1)
        #expect(abs(state.overallProgress - 0.1) < 0.0001)
    }

    @Test("DownloadActivityState does not jump backward when queued item reveals larger size")
    @MainActor
    func downloadActivityStateMonotonicOnLateSizeReveal() {
        let state = DownloadActivityState()
        let itemA = Self.makeActiveDownload(
            id: "BV1X_1",
            title: "Small Video",
            bytesTransferred: 100_000_000,
            expectedBytes: 100_000_000,
            fraction: 1.0,
            speed: 10_000_000,
            phase: .downloadingVideo
        )
        let itemB = Self.makeActiveDownload(
            id: "BV1Y_1",
            title: "Unknown Size Queued",
            bytesTransferred: 0,
            expectedBytes: nil,
            fraction: nil,
            speed: nil,
            phase: .queued
        )

        state.active = [itemA, itemB]
        let progressBeforeCompletion = state.overallProgress
        state.markCompleted(id: "BV1X_1", finalBytes: 100_000_000)
        #expect(state.overallProgress >= progressBeforeCompletion)

        // Item B reveals a 500MB total size -> overallProgress stays monotonic
        var itemBRevealed = itemB
        itemBRevealed.expectedBytes = 500_000_000
        itemBRevealed.bytesTransferred = 5_000_000
        itemBRevealed.fraction = 0.01
        itemBRevealed.phase = .downloadingVideo
        state.active = [itemBRevealed]
        #expect(state.overallProgress >= progressBeforeCompletion)
    }

    @Test("Live Activity payload stays compact and coalescing enforces 0.8s progress cadence")
    func liveActivityPayloadAndCoalescingPolicy() throws {
        let longTitle = String(repeating: "A", count: 500)
        let initial = DownloadActivityContentState(
            batchTotalCount: 3,
            completedCount: 0,
            activeCount: 3,
            overallProgress: 0.25,
            speedBytesPerSecond: 10_000_000,
            bytesTransferred: 50_000_000,
            expectedBytes: 200_000_000,
            currentTitle: longTitle,
            currentQualityLabel: "4K HDR",
            status: .downloading
        )
        let encoded = try JSONEncoder().encode(initial)
        #expect(encoded.count < 4096)
        #expect(initial.currentTitle.count <= DownloadActivityContentState.maxTitleLength)

        let nextProgress = DownloadActivityContentState(
            batchTotalCount: 3,
            completedCount: 0,
            activeCount: 3,
            overallProgress: 0.30,
            speedBytesPerSecond: 11_000_000,
            bytesTransferred: 60_000_000,
            expectedBytes: 200_000_000,
            currentTitle: longTitle,
            currentQualityLabel: "4K HDR",
            status: .downloading
        )
        let deferredDecision = DownloadLiveActivityUpdatePolicy.decision(
            previous: initial,
            next: nextProgress,
            lastPushUptime: 100.0,
            nowUptime: 100.2
        )
        if case .deferBy(let delay) = deferredDecision {
            #expect(abs(delay - 0.6) < 0.0001)
        } else {
            Issue.record("Expected .deferBy(~0.6), got \(deferredDecision)")
        }

        let readyDecision = DownloadLiveActivityUpdatePolicy.decision(
            previous: initial,
            next: nextProgress,
            lastPushUptime: 100.0,
            nowUptime: 100.85
        )
        #expect(readyDecision == .pushImmediately)

        let pausedState = DownloadActivityContentState(
            batchTotalCount: 3,
            completedCount: 0,
            activeCount: 3,
            overallProgress: 0.30,
            speedBytesPerSecond: nil,
            bytesTransferred: 60_000_000,
            expectedBytes: 200_000_000,
            currentTitle: longTitle,
            currentQualityLabel: "4K HDR",
            status: .paused
        )
        let statusDecision = DownloadLiveActivityUpdatePolicy.decision(
            previous: nextProgress,
            next: pausedState,
            lastPushUptime: 100.85,
            nowUptime: 100.90
        )
        #expect(statusDecision == .pushImmediately)
    }

    // MARK: - Right-Arrow Tap vs Long-Press 2x State Machine

    @Test("Right-arrow state machine distinguishes short tap (+10s), long hold (2x), cancel, and playbackEnded")
    func rightArrowTapAndHoldStateMachine() {
        var machine = PlayerRightArrowPressStateMachine()

        // Short tap (< 0.22s) triggers +10s seek
        let downAction = machine.keyDown(at: 10.0, canSeekForward: true, canHoldFastForward: true)
        #expect(downAction == .scheduleHoldTimer(delay: PlayerRightArrowPressStateMachine.holdThresholdSeconds))
        let staleGen = machine.generation
        let upAction = machine.keyUp(at: 10.12, canSeekForward: true)
        #expect(upAction == .seekForward)
        #expect(!machine.isPressed)
        #expect(!machine.isHoldingFastForward)
        // Late timer firing from previous press is ignored
        #expect(machine.holdTimerFired(generation: staleGen, canHoldFastForward: true) == .none)

        // Long press (>= 0.22s) enters 2x fast-forward and ends cleanly on release
        let holdDown = machine.keyDown(at: 20.0, canSeekForward: true, canHoldFastForward: true)
        #expect(holdDown == .scheduleHoldTimer(delay: PlayerRightArrowPressStateMachine.holdThresholdSeconds))
        let holdGen = machine.generation
        #expect(machine.holdTimerFired(generation: holdGen, canHoldFastForward: true) == .beginHoldFastForward)
        #expect(machine.isHoldingFastForward)
        #expect(machine.keyUp(at: 21.5, canSeekForward: true) == .endHoldFastForward)
        #expect(!machine.isHoldingFastForward)
        #expect(!machine.isPressed)

        // Focus loss / cancellation during hold releases 2x fast-forward
        _ = machine.keyDown(at: 30.0, canSeekForward: true, canHoldFastForward: true)
        #expect(machine.holdTimerFired(generation: machine.generation, canHoldFastForward: true) == .beginHoldFastForward)
        #expect(machine.cancel() == .endHoldFastForward)
        #expect(!machine.isHoldingFastForward)

        // Playback ended blocks forward seek and hold fast-forward
        #expect(machine.keyDown(at: 40.0, canSeekForward: false, canHoldFastForward: false) == .none)
        #expect(
            PlayerKeyboardShortcutPolicy.clampedSeekTarget(
                currentTime: 120, delta: 10, duration: 120, isSeekable: true, isPlaybackEnded: true
            ) == nil
        )
        #expect(
            PlayerKeyboardShortcutPolicy.clampedSeekTarget(
                currentTime: 120, delta: -10, duration: 120, isSeekable: true, isPlaybackEnded: true
            ) == 110
        )
    }

    @Test("Escape prioritizes text input, fullscreen danmaku composer, and danmaku tap popover before exiting fullscreen")
    func escapeOverlayPriorityOrder() {
        #expect(
            PlayerKeyboardShortcutPolicy.escapeAction(
                hasActiveTextInput: true,
                hasFullscreenDanmakuComposer: true,
                hasDanmakuTapPopover: true,
                isFullscreen: true,
                isInlinePortraitImmersive: false
            ) == .resignTextInput
        )
        #expect(
            PlayerKeyboardShortcutPolicy.escapeAction(
                hasActiveTextInput: false,
                hasFullscreenDanmakuComposer: true,
                hasDanmakuTapPopover: true,
                isFullscreen: true,
                isInlinePortraitImmersive: false
            ) == .dismissDanmakuComposer
        )
        #expect(
            PlayerKeyboardShortcutPolicy.escapeAction(
                hasActiveTextInput: false,
                hasFullscreenDanmakuComposer: false,
                hasDanmakuTapPopover: true,
                isFullscreen: true,
                isInlinePortraitImmersive: false
            ) == .dismissDanmakuPopover
        )
        #expect(
            PlayerKeyboardShortcutPolicy.escapeAction(
                hasActiveTextInput: false,
                hasFullscreenDanmakuComposer: false,
                hasDanmakuTapPopover: false,
                isFullscreen: true,
                isInlinePortraitImmersive: false
            ) == .exitFullscreen
        )
    }

    // MARK: - DownloadActivityState Edge Cases

    @Test("Cancelling residual paused or failed item after partial completion never emits fake 100% Completed")
    @MainActor
    func cancellingResidualItemDoesNotReportCompleted() {
        let state = DownloadActivityState()
        let itemA = Self.makeActiveDownload(
            id: "BV1DONE_1",
            title: "Finished Video",
            bytesTransferred: 100_000_000,
            expectedBytes: 100_000_000,
            fraction: 1.0,
            speed: 5_000_000,
            phase: .downloadingVideo
        )
        let itemB = Self.makeActiveDownload(
            id: "BV1PAUSED_1",
            title: "Paused Video",
            bytesTransferred: 20_000_000,
            expectedBytes: 100_000_000,
            fraction: 0.2,
            speed: nil,
            phase: .paused
        )

        state.active = [itemA, itemB]
        state.markCompleted(id: "BV1DONE_1", finalBytes: 100_000_000)
        #expect(state.batchStatus == .paused)
        #expect(state.completedCount == 1)

        // Cancel remaining paused item -> must clear batch rather than reporting 100% Completed
        state.markCancelled(id: "BV1PAUSED_1")
        #expect(state.batchStatus == nil)
        #expect(state.batchTotalCount == 0)
        #expect(state.completedCount == 0)
        #expect(state.contentState == nil)
    }

    @Test("DownloadActivityState prioritizes failed status over paused and prunes archived completions on new batch")
    @MainActor
    func failedStatusPriorityAndArchivedCompletionPruning() {
        let state = DownloadActivityState()
        let doneItem = Self.makeActiveDownload(
            id: "BV1OLD_1",
            title: "Old Done",
            bytesTransferred: 80_000_000,
            expectedBytes: 80_000_000,
            fraction: 1.0,
            speed: 8_000_000,
            phase: .downloadingVideo
        )
        let pausedItem = Self.makeActiveDownload(
            id: "BV1P_1",
            title: "Paused Item",
            bytesTransferred: 10_000_000,
            expectedBytes: 100_000_000,
            fraction: 0.1,
            speed: nil,
            phase: .paused
        )
        let failedItem = Self.makeActiveDownload(
            id: "BV1F_1",
            title: "Failed Item",
            bytesTransferred: 15_000_000,
            expectedBytes: 100_000_000,
            fraction: 0.15,
            speed: nil,
            phase: .failed("Network timeout")
        )

        state.active = [doneItem, pausedItem, failedItem]
        state.markCompleted(id: "BV1OLD_1", finalBytes: 80_000_000)
        #expect(state.batchStatus == .failed)
        #expect(state.leadTitle == "Failed Item")
        #expect(state.completedCount == 1)

        // Starting a fresh download after all in-flight items stopped prunes old archived completion
        let newItem = Self.makeActiveDownload(
            id: "BV1NEW_1",
            title: "Fresh Download",
            bytesTransferred: 5_000_000,
            expectedBytes: 50_000_000,
            fraction: 0.1,
            speed: 4_000_000,
            phase: .downloadingVideo
        )
        state.active = [newItem, pausedItem, failedItem]
        #expect(state.completedCount == 0)
        #expect(state.batchTotalCount == 3)
        #expect(state.batchBytesTransferred == 30_000_000)
        #expect(state.batchStatus == .downloading)
    }

    // MARK: - Interactive Deep Link & Downloads Dedup

    @Test("Interactive URL parser admits swiftpili://downloads and AppCoordinator deduplicates downloads stack")
    @MainActor
    func swiftPiliDownloadsInteractiveRoutingAndDedup() throws {
        let downloadsURL = try #require(URL(string: "swiftpili://downloads"))
        let unknownURL = try #require(URL(string: "swiftpili://unknown"))

        #expect(BiliURLParser.handlesContent(downloadsURL))
        #expect(BiliURLParser.localResult(downloadsURL) == .native(.downloads))
        #expect(!BiliURLParser.handlesContent(unknownURL))
        #expect(BiliURLParser.localResult(unknownURL) == .unsupported(unknownURL))

        let coordinator = AppCoordinator(playbackHookProvider: { nil })
        coordinator.navigate(to: .downloads)
        #expect(coordinator.stack(for: .home) == [.downloads])

        // Navigating to .downloads while already at .downloads does not duplicate
        coordinator.navigate(to: .downloads)
        #expect(coordinator.stack(for: .home) == [.downloads])

        // Navigating to .downloads from deeper route pops back to existing .downloads
        coordinator.navigate(to: .offlinePlayer("BV1TEST_1"))
        #expect(coordinator.stack(for: .home).count == 2)
        coordinator.navigate(to: .downloads)
        #expect(coordinator.stack(for: .home) == [.downloads])
    }

    // MARK: - Background Task Token Guard & Socket Interruption Policy

    @Test("DownloadBackgroundTaskTracker prevents stale or post-foreground expirations from deadlocking queue")
    func backgroundTaskTokenIsolation() {
        var tracker = DownloadBackgroundTaskTracker(isInBackground: false)
        let firstTaskID = UIBackgroundTaskIdentifier(rawValue: 101)
        let secondTaskID = UIBackgroundTaskIdentifier(rawValue: 202)

        #expect(tracker.markEnteredBackground(hasWork: true) == nil)
        let acceptedFirstTask = tracker.didBeginBackgroundTask(firstTaskID)
        #expect(acceptedFirstTask)
        #expect(!tracker.isQueueSuspended)

        // Returning to foreground ends firstTaskID and unblocks queue
        let endedOnForeground = tracker.markEnteringForeground()
        #expect(endedOnForeground == firstTaskID)
        #expect(!tracker.isInBackground)
        #expect(!tracker.isQueueSuspended)

        // Late expiration callback for firstTaskID must NOT suspend foreground queue
        let consumedLateExpiration = tracker.consumeExpiration(expiringID: firstTaskID)
        #expect(!consumedLateExpiration)
        #expect(!tracker.isQueueSuspended)

        // Entering background again acquires secondTaskID; stale firstTaskID expiration is ignored
        #expect(tracker.markEnteredBackground(hasWork: true) == nil)
        let acceptedSecondTask = tracker.didBeginBackgroundTask(secondTaskID)
        #expect(acceptedSecondTask)
        let consumedStaleExpiration = tracker.consumeExpiration(expiringID: firstTaskID)
        #expect(!consumedStaleExpiration)
        #expect(tracker.activeTaskID == secondTaskID)
        #expect(!tracker.isQueueSuspended)

        // Matching expiration for live secondTaskID while backgrounded suspends cleanly
        let consumedLiveExpiration = tracker.consumeExpiration(expiringID: secondTaskID)
        #expect(consumedLiveExpiration)
        #expect(tracker.activeTaskID == .invalid)
        #expect(tracker.isQueueSuspended)
    }

    @Test("Background socket interruption classifier matches networkConnectionLost and POSIX ECONNABORTED")
    func backgroundSocketInterruptionClassification() {
        let lostError = URLError(.networkConnectionLost)
        let posixAbort = NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(POSIXErrorCode.ECONNABORTED.rawValue)
        )
        let wrappedAbort = NSError(
            domain: NSURLErrorDomain,
            code: -1,
            userInfo: [NSUnderlyingErrorKey: posixAbort]
        )
        let unrelatedURL = URLError(.badURL)

        #expect(DownloadBackgroundSuspensionPolicy.isBackgroundSocketInterruption(lostError))
        #expect(DownloadBackgroundSuspensionPolicy.isBackgroundSocketInterruption(posixAbort))
        #expect(DownloadBackgroundSuspensionPolicy.isBackgroundSocketInterruption(wrappedAbort))
        #expect(DownloadBackgroundSuspensionPolicy.isBackgroundSocketInterruption(DownloadTransferError.backgroundSuspended))
        #expect(!DownloadBackgroundSuspensionPolicy.isBackgroundSocketInterruption(unrelatedURL))
        #expect(!DownloadBackgroundSuspensionPolicy.isBackgroundSocketInterruption(DownloadTransferError.outOfSpace))
    }
}

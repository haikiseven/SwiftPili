import Foundation
import Testing
@testable import SwiftPili

@Suite("Player More Sheet Policy")
struct PlayerMoreSheetPolicyTests {

    @Test("Online VOD standard mode exposes expected three-zone items without portrait shortcuts or resolution row")
    func onlineVODStandardLayout() {
        let context = PlayerMoreSheetContext(
            mode: .vod,
            isPortraitFullscreen: false,
            canOpenDetails: true,
            canCreateGIF: true,
            hasAvailableQualities: true,
            hasVideoChapters: true,
            showsAnimeOptions: false,
            hasDanmakuSettings: true,
            hasSponsorBlock: true,
            isVideoEnhancementAllowed: true,
            isVideoEnhancementEligible: true,
            hasVideoEnhancementPresentation: true,
            isEqualizerAllowed: true,
            hasEqualizerPresentation: true,
            hasDownload: true,
            hasHideVideo: true,
            hasBlockOwner: true,
            hasReport: true
        )

        #expect(PlayerMoreSheetPolicy.portraitShortcuts(for: context).isEmpty)
        #expect(
            PlayerMoreSheetPolicy.quickTiles(for: context) == [
                .createGIF,
                .castToTV,
                .subtitles,
                .sleepTimer,
                .aspectMode,
                .dynamicVideoHaptics,
                .videoEnhancement,
                .equalizer,
            ]
        )
        #expect(
            PlayerMoreSheetPolicy.preferenceItems(for: context) == [
                .playbackSpeed,
                .chapters,
                .danmakuSettings,
                .sponsorBlock,
                .resumeLastPosition,
                .loadingDisplayMode,
            ]
        )
        #expect(
            PlayerMoreSheetPolicy.managementItems(for: context) == [
                .playbackInfo,
                .download,
                .hideVideo,
                .blockOwner,
                .report,
            ]
        )
    }

    @Test("Portrait fullscreen exposes top shortcuts and resolution strip based on availability")
    func portraitFullscreenShortcutsAndResolution() {
        let withDetailsAndQualities = PlayerMoreSheetContext(
            mode: .vod,
            isPortraitFullscreen: true,
            canOpenDetails: true,
            hasAvailableQualities: true
        )
        #expect(
            PlayerMoreSheetPolicy.portraitShortcuts(for: withDetailsAndQualities) == [
                .switchToStandardView,
                .detailsAndEpisodes,
                .pureView,
            ]
        )
        #expect(
            PlayerMoreSheetPolicy.preferenceItems(for: withDetailsAndQualities).contains(.resolution)
        )

        let withoutDetailsOrQualities = PlayerMoreSheetContext(
            mode: .vod,
            isPortraitFullscreen: true,
            canOpenDetails: false,
            hasAvailableQualities: false
        )
        #expect(
            PlayerMoreSheetPolicy.portraitShortcuts(for: withoutDetailsOrQualities) == [
                .switchToStandardView,
                .pureView,
            ]
        )
        #expect(
            !PlayerMoreSheetPolicy.preferenceItems(for: withoutDetailsOrQualities).contains(.resolution)
        )
    }

    @Test("Anime playback enables Skip Intro & Outro alongside Resume Last Position")
    func animePreferences() {
        let context = PlayerMoreSheetContext(
            mode: .vod,
            showsAnimeOptions: true
        )

        let items = PlayerMoreSheetPolicy.preferenceItems(for: context)
        #expect(items.contains(.skipIntroOutro))
        #expect(items.contains(.resumeLastPosition))
    }

    @Test("Offline playback omits Cast, Resume Last Position, and portrait Resolution while retaining offline controls")
    func offlineModeVisibility() {
        let context = PlayerMoreSheetContext(
            mode: .offline,
            isPortraitFullscreen: true,
            canCreateGIF: true,
            hasAvailableQualities: true
        )

        let tiles = PlayerMoreSheetPolicy.quickTiles(for: context)
        #expect(!tiles.contains(.castToTV))
        #expect(tiles.contains(.createGIF))
        #expect(tiles.contains(.subtitles))
        #expect(tiles.contains(.sleepTimer))
        #expect(tiles.contains(.aspectMode))
        #expect(tiles.contains(.dynamicVideoHaptics))

        let prefs = PlayerMoreSheetPolicy.preferenceItems(for: context)
        #expect(prefs.contains(.playbackSpeed))
        #expect(!prefs.contains(.resolution))
        #expect(prefs.contains(.resumeLastPosition))
        #expect(prefs.contains(.loadingDisplayMode))

        #expect(PlayerMoreSheetPolicy.sleepTimerOptions(for: .offline).contains(.endOfVideo))
    }

    @Test("Live playback omits Dynamic Video Haptics, Speed, Resume, and End-of-Video sleep timer")
    func liveModeVisibility() {
        let context = PlayerMoreSheetContext(
            mode: .live,
            isPortraitFullscreen: false,
            canCreateGIF: false,
            hasAvailableQualities: true
        )

        let tiles = PlayerMoreSheetPolicy.quickTiles(for: context)
        #expect(tiles.contains(.castToTV))
        #expect(tiles.contains(.subtitles))
        #expect(tiles.contains(.sleepTimer))
        #expect(tiles.contains(.aspectMode))
        #expect(!tiles.contains(.dynamicVideoHaptics))
        #expect(!tiles.contains(.createGIF))

        let prefs = PlayerMoreSheetPolicy.preferenceItems(for: context)
        #expect(!prefs.contains(.playbackSpeed))
        #expect(!prefs.contains(.resolution))
        #expect(!prefs.contains(.resumeLastPosition))
        #expect(prefs == [.loadingDisplayMode])

        let sleepOptions = PlayerMoreSheetPolicy.sleepTimerOptions(for: .live)
        #expect(!sleepOptions.contains(.endOfVideo))
        #expect(sleepOptions == [.off, .minutes(15), .minutes(30), .minutes(60)])
    }

    @Test("Video Enhancement and Equalizer tiles respect experimental flags, eligibility, and presentation scope")
    func experimentalFeatureGating() {
        let disallowed = PlayerMoreSheetContext(
            mode: .vod,
            isVideoEnhancementAllowed: false,
            isVideoEnhancementEligible: true,
            hasVideoEnhancementPresentation: true,
            isEqualizerAllowed: false,
            hasEqualizerPresentation: true
        )
        #expect(!PlayerMoreSheetPolicy.quickTiles(for: disallowed).contains(.videoEnhancement))
        #expect(!PlayerMoreSheetPolicy.quickTiles(for: disallowed).contains(.equalizer))

        let ineligibleStream = PlayerMoreSheetContext(
            mode: .vod,
            isVideoEnhancementAllowed: true,
            isVideoEnhancementEligible: false,
            hasVideoEnhancementPresentation: true,
            isEqualizerAllowed: true,
            hasEqualizerPresentation: false
        )
        #expect(!PlayerMoreSheetPolicy.quickTiles(for: ineligibleStream).contains(.videoEnhancement))
        #expect(!PlayerMoreSheetPolicy.quickTiles(for: ineligibleStream).contains(.equalizer))

        let missingScope = PlayerMoreSheetContext(
            mode: .vod,
            isVideoEnhancementAllowed: true,
            isVideoEnhancementEligible: true,
            hasVideoEnhancementPresentation: false,
            isEqualizerAllowed: true,
            hasEqualizerPresentation: true
        )
        #expect(!PlayerMoreSheetPolicy.quickTiles(for: missingScope).contains(.videoEnhancement))
        #expect(PlayerMoreSheetPolicy.quickTiles(for: missingScope).contains(.equalizer))
    }

    @Test("Speed presets and aspect mode cycling remain deterministic")
    func presetsAndScaleModeCycle() {
        #expect(PlayerMoreSheetPolicy.playbackRates == [0.5, 0.75, 1.0, 1.25, 1.5, 2.0])
        #expect(PlayerMoreSheetPolicy.nextScaleMode(after: .fit) == .fill)
        #expect(PlayerMoreSheetPolicy.nextScaleMode(after: .fill) == .stretch)
        #expect(PlayerMoreSheetPolicy.nextScaleMode(after: .stretch) == .fit)
    }

    @Test("Follow-up action admission, invalidation dismiss, and controls hold transitions are guarded")
    func followUpAndHoldTransitions() {
        #expect(
            PlayerMoreSheetPolicy.shouldExecuteFollowUp(.createGIF, isAdmitted: true) == .createGIF
        )
        #expect(
            PlayerMoreSheetPolicy.shouldExecuteFollowUp(.createGIF, isAdmitted: false) == nil
        )
        #expect(
            PlayerMoreSheetPolicy.shouldExecuteFollowUp(nil, isAdmitted: true) == nil
        )

        #expect(PlayerMoreSheetPolicy.shouldDismissForInvalidation(isPresented: true, isAdmitted: false))
        #expect(!PlayerMoreSheetPolicy.shouldDismissForInvalidation(isPresented: true, isAdmitted: true))
        #expect(!PlayerMoreSheetPolicy.shouldDismissForInvalidation(isPresented: false, isAdmitted: false))

        #expect(PlayerMoreSheetPolicy.shouldHoldControls(isMorePresented: true, hasActiveOwnedSubSheet: false))
        #expect(PlayerMoreSheetPolicy.shouldHoldControls(isMorePresented: false, hasActiveOwnedSubSheet: true))
        #expect(!PlayerMoreSheetPolicy.shouldHoldControls(isMorePresented: false, hasActiveOwnedSubSheet: false))

        #expect(
            !PlayerMoreSheetPolicy.shouldReleaseHoldOnMoreDismiss(
                pendingFollowUp: .videoEnhancement,
                hasActiveOwnedSubSheet: false
            )
        )
        #expect(
            !PlayerMoreSheetPolicy.shouldReleaseHoldOnMoreDismiss(
                pendingFollowUp: .equalizer,
                hasActiveOwnedSubSheet: false
            )
        )
        #expect(
            PlayerMoreSheetPolicy.shouldReleaseHoldOnMoreDismiss(
                pendingFollowUp: .switchToStandardView,
                hasActiveOwnedSubSheet: false
            )
        )
        #expect(
            PlayerMoreSheetPolicy.shouldReleaseHoldOnMoreDismiss(
                pendingFollowUp: .castToTV,
                hasActiveOwnedSubSheet: false
            )
        )
        #expect(
            PlayerMoreSheetPolicy.shouldReleaseHoldOnMoreDismiss(
                pendingFollowUp: nil,
                hasActiveOwnedSubSheet: false
            )
        )
        #expect(
            !PlayerMoreSheetPolicy.shouldReleaseHoldOnMoreDismiss(
                pendingFollowUp: nil,
                hasActiveOwnedSubSheet: true
            )
        )
    }
}

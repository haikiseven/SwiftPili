import Foundation
import SwiftUI
import Testing
import UIKit
@testable import SwiftPili

@Suite("Player More UIMenu Policy")
struct PlayerMoreSheetPolicyTests {

    @Test("Online VOD standard mode exposes compact UIMenu top ControlGroup, current-video playback items, and feedback items")
    func onlineVODStandardMenuLayout() {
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
            PlayerMoreSheetPolicy.topActions(for: context) == [
                .castToTV,
                .download,
                .createGIF,
            ]
        )
        #expect(
            PlayerMoreSheetPolicy.playbackItems(for: context) == [
                .playbackSpeed,
                .subtitles,
                .chapters,
                .displayAndAudio,
                .danmakuSettings,
                .sponsorBlock,
                .sleepTimer,
            ]
        )
        #expect(
            PlayerMoreSheetPolicy.displayAudioFeatures(for: context) == [
                .aspectMode,
                .videoEnhancement,
                .equalizer,
                .dynamicVideoHaptics,
            ]
        )
        #expect(
            PlayerMoreSheetPolicy.feedbackItems(for: context) == [
                .hideVideo,
                .blockOwner,
                .report,
            ]
        )
    }

    @Test("Portrait fullscreen exposes top shortcuts and resolution submenu based on availability")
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
            PlayerMoreSheetPolicy.playbackItems(for: withDetailsAndQualities).contains(.resolution)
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
            !PlayerMoreSheetPolicy.playbackItems(for: withoutDetailsOrQualities).contains(.resolution)
        )
    }

    @Test("Offline playback omits Cast and portrait Resolution while retaining Speed, Subtitles, GIF, and End-of-Video sleep timer")
    func offlineModeVisibility() {
        let context = PlayerMoreSheetContext(
            mode: .offline,
            isPortraitFullscreen: true,
            canCreateGIF: true,
            hasAvailableQualities: true
        )

        let topActions = PlayerMoreSheetPolicy.topActions(for: context)
        #expect(topActions == [.createGIF])

        let items = PlayerMoreSheetPolicy.playbackItems(for: context)
        #expect(items.contains(.playbackSpeed))
        #expect(items.contains(.subtitles))
        #expect(!items.contains(.resolution))

        let displayFeatures = PlayerMoreSheetPolicy.displayAudioFeatures(for: context)
        #expect(displayFeatures.contains(.aspectMode))
        #expect(displayFeatures.contains(.dynamicVideoHaptics))

        #expect(PlayerMoreSheetPolicy.sleepTimerOptions(for: .offline).contains(.endOfVideo))
    }

    @Test("Live playback omits Speed, Subtitles, Dynamic Video Haptics, and End-of-Video sleep timer")
    func liveModeVisibility() {
        let context = PlayerMoreSheetContext(
            mode: .live,
            isPortraitFullscreen: false,
            canCreateGIF: false,
            hasAvailableQualities: true
        )

        #expect(PlayerMoreSheetPolicy.topActions(for: context) == [.castToTV])

        let items = PlayerMoreSheetPolicy.playbackItems(for: context)
        #expect(!items.contains(.playbackSpeed))
        #expect(!items.contains(.subtitles))
        #expect(!items.contains(.resolution))
        #expect(items == [.displayAndAudio, .sleepTimer])

        let displayFeatures = PlayerMoreSheetPolicy.displayAudioFeatures(for: context)
        #expect(displayFeatures == [.aspectMode])

        let sleepOptions = PlayerMoreSheetPolicy.sleepTimerOptions(for: .live)
        #expect(!sleepOptions.contains(.endOfVideo))
        #expect(sleepOptions == [.off, .minutes(15), .minutes(30), .minutes(60)])
    }

    @Test("Video Enhancement and Equalizer menu sections respect experimental flags, eligibility, and presentation scope")
    func experimentalFeatureGating() {
        let disallowed = PlayerMoreSheetContext(
            mode: .vod,
            isVideoEnhancementAllowed: false,
            isVideoEnhancementEligible: true,
            hasVideoEnhancementPresentation: true,
            isEqualizerAllowed: false,
            hasEqualizerPresentation: true
        )
        #expect(!PlayerMoreSheetPolicy.displayAudioFeatures(for: disallowed).contains(.videoEnhancement))
        #expect(!PlayerMoreSheetPolicy.displayAudioFeatures(for: disallowed).contains(.equalizer))

        let ineligibleStream = PlayerMoreSheetContext(
            mode: .vod,
            isVideoEnhancementAllowed: true,
            isVideoEnhancementEligible: false,
            hasVideoEnhancementPresentation: true,
            isEqualizerAllowed: true,
            hasEqualizerPresentation: false
        )
        #expect(!PlayerMoreSheetPolicy.displayAudioFeatures(for: ineligibleStream).contains(.videoEnhancement))
        #expect(!PlayerMoreSheetPolicy.displayAudioFeatures(for: ineligibleStream).contains(.equalizer))

        let missingScope = PlayerMoreSheetContext(
            mode: .vod,
            isVideoEnhancementAllowed: true,
            isVideoEnhancementEligible: true,
            hasVideoEnhancementPresentation: false,
            isEqualizerAllowed: true,
            hasEqualizerPresentation: true
        )
        #expect(!PlayerMoreSheetPolicy.displayAudioFeatures(for: missingScope).contains(.videoEnhancement))
        #expect(PlayerMoreSheetPolicy.displayAudioFeatures(for: missingScope).contains(.equalizer))
    }

    @Test("Speed presets, aspect mode cycling, and owned sub-sheet hold remain deterministic")
    func presetsAndSubSheetHold() {
        #expect(PlayerMoreSheetPolicy.playbackRates == [0.5, 0.75, 1.0, 1.25, 1.5, 2.0])
        #expect(PlayerMoreSheetPolicy.nextScaleMode(after: .fit) == .fill)
        #expect(PlayerMoreSheetPolicy.nextScaleMode(after: .fill) == .stretch)
        #expect(PlayerMoreSheetPolicy.nextScaleMode(after: .stretch) == .fit)
        #expect(PlayerMoreSheetPolicy.shouldHoldControls(isMenuPresented: true, hasActiveOwnedSubSheet: false))
        #expect(PlayerMoreSheetPolicy.shouldHoldControls(isMenuPresented: false, hasActiveOwnedSubSheet: true))
        #expect(!PlayerMoreSheetPolicy.shouldHoldControls(isMenuPresented: false, hasActiveOwnedSubSheet: false))
    }

    @Test("Wide landscape fullscreen deduplicates controls already visible on the expanded top bar so the menu fits without overflow")
    func wideFullscreenDeduplicatesToolbarControls() {
        let context = PlayerMoreSheetContext(
            mode: .vod,
            canCreateGIF: true,
            hasVideoChapters: true,
            hasDanmakuSettings: true,
            hasSponsorBlock: true,
            hasDownload: true,
            hasReport: true,
            omitsExpandedToolbarDuplicates: true
        )

        #expect(PlayerMoreSheetPolicy.topActions(for: context) == [.download, .createGIF])
        #expect(
            PlayerMoreSheetPolicy.playbackItems(for: context) == [
                .playbackSpeed,
                .chapters,
                .displayAndAudio,
                .sleepTimer,
            ]
        )
    }

    @Test("PlayerMoreUIKitButton keeps its active UIMenu instance untouched across SwiftUI updates while presented")
    @MainActor
    func uikitMenuButtonFreezesMenuInstanceWhileOpen() {
        let button = PlayerMoreUIKitButton(triggerStyle: .playerChrome)
        button.buildMenuElements = {
            [UIAction(title: "Test") { _ in }]
        }
        button.refreshDeferredMenuIfIdle()
        let idleMenu = button.menu
        #expect(idleMenu != nil)

        button.refreshDeferredMenuIfIdle()
        #expect(button.menu !== idleMenu)
    }

    @Test("Standard sheet surface policy resolves uniform Light or Dark appearance from system traits or explicit app mode")
    func standardSheetSurfaceColorSchemeResolution() {
        #expect(
            AppStandardSheetSurfacePolicy.resolvedColorScheme(
                appearance: .system,
                systemInterfaceStyle: .light
            ) == .light
        )
        #expect(
            AppStandardSheetSurfacePolicy.resolvedColorScheme(
                appearance: .system,
                systemInterfaceStyle: .dark
            ) == .dark
        )
        #expect(
            AppStandardSheetSurfacePolicy.resolvedColorScheme(
                appearance: .light,
                systemInterfaceStyle: .dark
            ) == .light
        )
        #expect(
            AppStandardSheetSurfacePolicy.resolvedColorScheme(
                appearance: .dark,
                systemInterfaceStyle: .light
            ) == .dark
        )
    }

    @Test("Bezel-aware comment composer clears Home Indicator at rest and hugs keyboard when elevated while portrait sheet stays compact")
    @MainActor
    func composerBezelClearanceAndPortraitCommentsDetent() {
        #expect(PortraitFullscreenCommentsSheet.defaultCompactHeightFraction == 0.70)

        let restingOnNotchedPhone = CommentComposerMorphContainer<EmptyView>.resolvedBottomPadding(
            ignoresContainerBottomSafeArea: true,
            physicalBottomSafeArea: 34,
            keyboardEffectiveBottomInset: 34
        )
        #expect(restingOnNotchedPhone == 40)

        let elevatedWithKeyboard = CommentComposerMorphContainer<EmptyView>.resolvedBottomPadding(
            ignoresContainerBottomSafeArea: true,
            physicalBottomSafeArea: 34,
            keyboardEffectiveBottomInset: 336
        )
        #expect(elevatedWithKeyboard == IPadKeyboardComposerLayout.keyboardBottomSpacing)

        let standardSafeAreaRespecting = CommentComposerMorphContainer<EmptyView>.resolvedBottomPadding(
            ignoresContainerBottomSafeArea: false,
            physicalBottomSafeArea: 34,
            keyboardEffectiveBottomInset: 34
        )
        #expect(standardSafeAreaRespecting == IPadKeyboardComposerLayout.keyboardBottomSpacing)
    }

    @Test("KeyboardAnimation parses UIKit curve 7 notifications and falls back cleanly on zero duration")
    @MainActor
    func keyboardAnimationNotificationCurve7() {
        let showNote = Notification(
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil,
            userInfo: [
                UIResponder.keyboardAnimationDurationUserInfoKey: 0.25,
                UIResponder.keyboardAnimationCurveUserInfoKey: 7,
            ]
        )
        let resolved = KeyboardAnimation.animation(from: showNote)
        #expect(resolved == KeyboardAnimation.current)

        let zeroDurationNote = Notification(
            name: UIResponder.keyboardWillHideNotification,
            object: nil,
            userInfo: [
                UIResponder.keyboardAnimationDurationUserInfoKey: 0.0,
                UIResponder.keyboardAnimationCurveUserInfoKey: 7,
            ]
        )
        let fallbackResolved = KeyboardAnimation.animation(from: zeroDurationNote)
        #expect(fallbackResolved == KeyboardAnimation.current)
    }
}

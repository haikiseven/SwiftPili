import SwiftUI
import UIKit

@MainActor
struct PlayerControlsInput {
	let player: PlayerViewModel
	let owner: String
	let isCurrentOwner: Bool
	let screenLease: PlayerOwnerLease?
	let presentationReceipt: PlayerPresentationReceipt?
	let fullscreenHostIdentity: UUID?
	let gestureDisplay: PlayerGestureDisplay
	let liveQualityControl: LiveQualityControl?
	let pageNavigationActions: PlayerPageNavigationActions?
	let showsAnimeOptions: Bool
	let chromeInsets: PlayerChromeInsets
	let transportPlacement: PlayerTransportPlacement
	let suppressTransportRow: Bool
	var containerHeight: CGFloat = 0
	var suppressScrubPreview: Bool = false
	var controlAnimation: Animation? = nil
	@Binding var danmakuPanelPresented: Bool
	@Binding var subtitlePanelPresented: Bool
	@Binding var showSponsorBlock: Bool
	@Binding var playlistPanelPresented: Bool
	var onOpenComments: (() -> Void)? = nil
	var onOpenVideoEnhancementDrawer: ((PlayerVideoEnhancementPresentation) -> Void)? = nil
	var onOpenEqualizerDrawer: ((PlayerEqualizerDrawerRequest) -> Void)? = nil
	var onOpenDanmakuList: (() -> Void)? = nil
	var onOpenChapters: (() -> Void)? = nil

	func topInput(sceneID: UUID?, enabled: Binding<Bool>, panels: PlayerMorePanelController) -> PlayerTopControlsInput {
		PlayerTopControlsInput(
			player: player,
			screenLease: screenLease,
			presentationReceipt: presentationReceipt,
			fullscreenHostIdentity: fullscreenHostIdentity,
			liveQualityControl: liveQualityControl,
			pageNavigationActions: pageNavigationActions,
			showsAnimeOptions: showsAnimeOptions,
			chromeInsets: chromeInsets,
			danmakuPanelPresented: $danmakuPanelPresented,
			subtitlePanelPresented: $subtitlePanelPresented,
			showSponsorBlock: $showSponsorBlock,
			playlistPanelPresented: $playlistPanelPresented,
			onOpenComments: onOpenComments,
			onOpenVideoEnhancementDrawer: onOpenVideoEnhancementDrawer,
			onOpenEqualizerDrawer: onOpenEqualizerDrawer,
			danmakuEnabled: enabled, appSceneID: sceneID, morePanels: panels,
			onOpenDanmakuList: onOpenDanmakuList,
			onOpenChapters: onOpenChapters
		)
	}
}

struct PlayerControlsDisplay {
	var sceneID: UUID?
	var active: Bool
	var scale: CGFloat
	var accent: UIColor
	var motion: AppMotionPreferences
	var accessibilityEnabled: Bool
	var localeIdentifier: String
	var enabled: Bool = true
}

extension PlayerControlsDisplay {
	@MainActor
	init(_ env: AppServiceEnvironment, motion: AppMotionPreferences = .current) {
		let resolvedMotion = AppMotionPreferences(
			reduceMotion: env.effectiveReduceMotion || motion.reduceMotion,
			prefersCrossFade: motion.prefersCrossFade)
		self.init(sceneID: env.appSceneID, active: env.isSceneActive, scale: env.displayScale,
				  accent: env.resolve(Color.biliAccent), motion: resolvedMotion,
				  accessibilityEnabled: env.accessibilityEnabled, localeIdentifier: env.locale.identifier,
				  enabled: env.isEnabled)
	}
}

struct PlayerDrawerDrag {
	var translation: CGSize = .zero

	var offset: CGSize {
		CGSize(width: max(0, translation.width), height: max(0, translation.height))
	}

	func shouldDismiss(predicted: CGSize) -> Bool {
		translation.height > 44 || translation.width > 44 || predicted.height > 110 || predicted.width > 110
	}

	func shouldDismiss(velocity: CGPoint) -> Bool {
		let rate = UIScrollView.DecelerationRate.normal.rawValue
		let projection = rate / (1 - rate) / 1000
		return shouldDismiss(predicted: CGSize(width: translation.width + velocity.x * projection,
											  height: translation.height + velocity.y * projection))
	}
}

final class PlayerDrawerBackdropView: UIView {
	var onDismiss: (() -> Void)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		// Keep the view itself opaque to hit testing even with a nearly clear fill.
		backgroundColor = UIColor.black.withAlphaComponent(0.001)
		addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dismiss)))
	}

	required init?(coder: NSCoder) { fatalError() }

	@objc func dismiss() { onDismiss?() }
}

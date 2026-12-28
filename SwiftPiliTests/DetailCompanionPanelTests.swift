import UIKit
import Testing
@testable import SwiftPili

@MainActor
struct DetailCompanionPanelTests {
	@Test func fullscreenReleasesCoverOrientationOnlyWhenDisplayChanges() {
		let request = PlayerFullscreenHostController.displayOrientationRequest
		for portrait in [false, true] {
			#expect(request(nil, true, portrait) == nil)
			#expect(request(nil, false, portrait) == nil)
			#expect(request(true, false, portrait) == UIInterfaceOrientationMask())
			#expect(request(false, false, portrait) == nil)
			#expect(request(true, true, portrait) == nil)
		}
		#expect(request(false, true, false) == .landscape)
		#expect(request(false, true, true) == .portrait)
	}

	@Test func fullscreenRotationAndPadResizingDoNotTriggerDisplayHandoff() {
		let lock = DeviceCapability.supportsOrientationLock(idiom:horizontalSizeClass:verticalSizeClass:)
		let request = PlayerFullscreenHostController.displayOrientationRequest
		let phone = lock(.phone, .compact, .regular)
		let proMaxLandscape = lock(.phone, .regular, .compact)
		let unfolded = lock(.phone, .regular, .regular)
		#expect(request(phone, lock(.phone, .compact, .compact), false) == nil)
		#expect(request(phone, proMaxLandscape, false) == nil)
		#expect(request(lock(.pad, .regular, .regular), lock(.pad, .compact, .regular), false) == nil)
		#expect(request(proMaxLandscape, unfolded, false) == UIInterfaceOrientationMask())
		#expect(request(unfolded, phone, false) == .landscape)
	}

	@Test func portraitUsesInlineDetailsAtRegularWidth() {
		for size in [CGSize(width: 669, height: 951), CGSize(width: 430, height: 932),
					 CGSize(width: 834, height: 1194), .zero] {
			#expect(!DetailSplitPolicy.usesSplit(isRegularWidth: true, supportsPadSplit: true, containerSize: size))
		}
		#expect(DetailSplitPolicy.usesSplit(isRegularWidth: true, supportsPadSplit: true,
											containerSize: CGSize(width: 951, height: 669)))
	}

	@Test func commentsFillTheSideColumnAcrossResizes() {
		let panel = UIView(frame: CGRect(x: 0, y: 0, width: 340, height: 410))
		let thread = UIView()
		DetailCompanionPanel.embed(thread, in: panel)
		for width: CGFloat in [340, 420, 620, 340] {
			panel.frame.size.width = width
			panel.layoutIfNeeded()
			#expect(panel.subviews == [thread])
			#expect(thread.frame == panel.bounds)
			#expect(!thread.isHidden)
		}
	}

	@Test func sideCommentsRespectTheDisplayAndKeepTheKeyboardConstraintIndependent() async throws {
		let scene = try await activeMessageTestScene()
		let window = UIWindow(windowScene: scene)
		let controller = UIViewController()
		window.rootViewController = controller
		window.isHidden = false
		defer { window.isHidden = true }
		let stage = BangumiStageOverlayView()
		stage.frame = controller.view.bounds
		controller.view.addSubview(stage)
		DetailCompanionPanel.embed(UIView(), in: stage.panel)
		stage.panel.isHidden = false
		for layout in [UIUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
			stage.semanticContentAttribute = layout == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
			for docked in [false, true, false] {
				stage.placePanel(width: 300, visible: true, docked: docked, reduceMotion: true)
				window.layoutIfNeeded()
				stage.layoutIfNeeded()
				let frame = stage.panel.frame
				let safe = stage.safeAreaLayoutGuide.layoutFrame
				let folded = stage.usesFoldingDetailLayout
				let margin: CGFloat = folded ? 12 : 24
				let bounds = folded ? stage.bounds : safe
				let gap = layout == .rightToLeft ? frame.minX - bounds.minX : bounds.maxX - frame.maxX
				#expect(abs(gap - margin) < 1)
				#expect(stage.panel.layer.cornerRadius == (folded ? DetailStageLayout.playerCornerRadius : DetailStageLayout.panelCornerRadius))
				if docked {
					#expect(abs(frame.maxY + AppSpacing.s - stage.keyboardLayoutGuide.layoutFrame.minY) < 1)
				} else {
					#expect(abs(frame.maxY + margin - bounds.maxY) < 1)
				}
				#expect(stage.panel.subviews.first?.frame == stage.panel.bounds)
			}
		}
	}

	@Test("Device capability isolates Pro Max landscape from Duo unfolded and iPad")
	func deviceCapabilityMatrix() {
		// Standard iPhone portrait & landscape
		for v: UIUserInterfaceSizeClass in [.regular, .compact] {
			#expect(!DeviceCapability.isExpandedRegularCanvas(horizontalSizeClass: .compact, verticalSizeClass: v))
			#expect(DeviceCapability.supportsOrientationLock(idiom: .phone, horizontalSizeClass: .compact, verticalSizeClass: v))
			#expect(!DeviceCapability.supportsPadDetailSplit(idiom: .phone, horizontalSizeClass: .compact, verticalSizeClass: v))
			#expect(DeviceCapability.usesCompactPortraitVideoFraming(idiom: .phone, horizontalSizeClass: .compact, verticalSizeClass: v))
		}

		// Large iPhone (Plus / Pro Max) in landscape reports (regular, compact): MUST remain phone-class.
		#expect(!DeviceCapability.isExpandedRegularCanvas(horizontalSizeClass: .regular, verticalSizeClass: .compact))
		#expect(DeviceCapability.supportsOrientationLock(idiom: .phone, horizontalSizeClass: .regular, verticalSizeClass: .compact))
		#expect(!DeviceCapability.supportsPadDetailSplit(idiom: .phone, horizontalSizeClass: .regular, verticalSizeClass: .compact))
		#expect(DeviceCapability.usesCompactPortraitVideoFraming(idiom: .phone, horizontalSizeClass: .regular, verticalSizeClass: .compact))
		#expect(!DetailSplitPolicy.usesSplit(
			isRegularWidth: true,
			supportsPadSplit: DeviceCapability.supportsPadDetailSplit(idiom: .phone, horizontalSizeClass: .regular, verticalSizeClass: .compact),
			containerSize: CGSize(width: 956, height: 440)
		))

		// Unfolded Duo inner screen reports (regular, regular) with phone idiom.
		#expect(DeviceCapability.isExpandedRegularCanvas(horizontalSizeClass: .regular, verticalSizeClass: .regular))
		#expect(!DeviceCapability.supportsOrientationLock(idiom: .phone, horizontalSizeClass: .regular, verticalSizeClass: .regular))
		#expect(DeviceCapability.supportsPadDetailSplit(idiom: .phone, horizontalSizeClass: .regular, verticalSizeClass: .regular))
		#expect(!DeviceCapability.usesCompactPortraitVideoFraming(idiom: .phone, horizontalSizeClass: .regular, verticalSizeClass: .regular))
		#expect(DetailSplitPolicy.usesSplit(
			isRegularWidth: true,
			supportsPadSplit: DeviceCapability.supportsPadDetailSplit(idiom: .phone, horizontalSizeClass: .regular, verticalSizeClass: .regular),
			containerSize: CGSize(width: 951, height: 669)
		))

		// iPad full screen & narrow split never lock orientation and always support split when regular width.
		for h: UIUserInterfaceSizeClass in [.regular, .compact] {
			#expect(!DeviceCapability.supportsOrientationLock(idiom: .pad, horizontalSizeClass: h, verticalSizeClass: .regular))
			#expect(DeviceCapability.supportsPadDetailSplit(idiom: .pad, horizontalSizeClass: h, verticalSizeClass: .regular))
			#expect(!DeviceCapability.usesCompactPortraitVideoFraming(idiom: .pad, horizontalSizeClass: h, verticalSizeClass: .regular))
		}
	}

	@Test("Message center split rejects compact-height landscape phones")
	func messageCenterRejectsLandscapePhoneSplit() {
		let controller = UIViewController()
		controller.view.frame = CGRect(x: 0, y: 0, width: 956, height: 440)
		controller.traitOverrides.horizontalSizeClass = .regular
		controller.traitOverrides.verticalSizeClass = .compact
		controller.updateTraitsIfNeeded()
		#expect(!MessageCenterPage.usesSplit(in: controller, supportsPadSplit: true, division: nil))

		controller.view.frame = CGRect(x: 0, y: 0, width: 956, height: 669)
		controller.traitOverrides.verticalSizeClass = .regular
		controller.updateTraitsIfNeeded()
		#expect(MessageCenterPage.usesSplit(in: controller, supportsPadSplit: true, division: nil))
	}
}

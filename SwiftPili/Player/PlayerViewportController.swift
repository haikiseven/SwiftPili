import SwiftUI
import UIKit

/// The media plane moves during portrait dismissal. The interaction controller
/// stays in viewport coordinates, including when the video is aspect-fitted.
final class PlayerViewportController: UIViewController {
	@MainActor
	struct Configuration {
		let input: PlayerMediaStageView.Input
		let chrome: PlayerStageController.Chrome
		let panels: PlayerMorePanelController
		let overlays: PlayerStageController.Overlays
		let layout: PlayerViewportController.Layout
		let collapsed: Bool
		let compactInline: Bool
		let ownsTouch: Bool
		let accessories: PlayerStageAccessories
		let interaction: PlayerInteractionMount
		private let renderer: UIViewController?
		let motion: AppMotionPreferences
		let preferences: PlayerControlsContainer.Preferences

		init(input: PlayerMediaStageView.Input, chrome: PlayerStageController.Chrome, panels: PlayerMorePanelController,
			 overlays: PlayerStageController.Overlays, layout: PlayerViewportController.Layout,
			 allocatedInlineSize: CGSize?, ownsTouch: Bool,
			 accessories: PlayerStageAccessories, interaction: PlayerInteractionMount, motion: AppMotionPreferences) {
			collapsed = Layout.isCollapsed(allocatedInlineSize)
			compactInline = PlayerViewportController.isCompactInlineHeight(allocatedInlineSize?.height)
			self.ownsTouch = ownsTouch
			self.motion = motion
			preferences = .current()
			self.layout = layout
			self.accessories = accessories
			self.interaction = interaction
			self.input = input
			self.chrome = chrome
			self.panels = panels
			self.overlays = overlays
			renderer = input.renderLease == nil ? nil : input.player.backend.renderViewController
		}
	}

	private var lastAppliedCollapsed: Bool?
	private var lastAppliedCompactInline: Bool?

	func canApplyGeometryOnly(for configuration: Configuration) -> Bool {
		needsDetach && lastAppliedCollapsed == configuration.collapsed && lastAppliedCompactInline == configuration.compactInline
	}

	func canTrackInlineGeometry(collapsed: Bool, viewportHeight: CGFloat) -> Bool {
		needsDetach && lastAppliedCollapsed == collapsed
	}

	func needsCompactInlineSync(for viewportHeight: CGFloat) -> Bool {
		lastAppliedCompactInline != Self.isCompactInlineHeight(viewportHeight)
	}

	private static func isCompactInlineHeight(_ height: CGFloat?) -> Bool {
		guard let height, height > 0 else { return false }
		return height < 250
	}

	func setInlineScrollCondensing(_ active: Bool) {
		stage.isInlineScrollCondensing = active
	}

	func applyInlineGeometry(_ nextLayout: Layout) {
		stage.isInlineScrollCondensing = true
		updateLayout(nextLayout, animated: false)
	}

	func applyGeometryOnly(_ configuration: Configuration) {
		let active = configuration.input.active && !configuration.collapsed
		view.isUserInteractionEnabled = active
		view.alpha = configuration.collapsed ? 0 : 1
		dismissGate.setHeld(configuration.ownsTouch && active, policy: .playerTouch)
		updateLayout(configuration.layout, animated: false)
	}

	func apply(_ configuration: Configuration, environment: AppServiceEnvironment,
			   animated: Bool, disablesAnimations: Bool) {
		needsDetach = true
		lastAppliedCollapsed = configuration.collapsed
		lastAppliedCompactInline = configuration.compactInline
		let active = configuration.input.active && !configuration.collapsed
		view.isUserInteractionEnabled = active
		view.alpha = configuration.collapsed ? 0 : 1
		dismissGate.setHeld(configuration.ownsTouch && active, policy: .playerTouch)

		let motion = configuration.motion
		let preferences = configuration.preferences
		updateLayout(configuration.layout, animated: animated && !motion.reducesGeometry)
		stage.bind(configuration.input, chrome: configuration.chrome, panels: configuration.panels,
				   overlays: configuration.overlays, environment: environment, motion: motion,
				   preferences: preferences, disablesAnimations: disablesAnimations)
		configuration.accessories.apply(to: accessories, display: .init(environment, motion: motion),
										preferences: preferences, reduceMotion: environment.effectiveReduceMotion)
		configuration.interaction.apply(to: interaction, environment: environment, animated: animated)
	}

	struct Layout {
		let aspect: CGFloat?
		let offset: CGFloat
		let radius: CGFloat

		@MainActor
		static func resolve(immersive: Bool, portraitImmersive: Bool, aspect: @autoclosure () -> CGFloat,
							dragOffset: @autoclosure () -> CGFloat, inlineRadius: CGFloat,
							restoringInline: @autoclosure () -> Bool) -> Self {
			let drag = portraitImmersive ? dragOffset() : 0
			let radius = immersive ? 0 : max(
				inlineRadius,
				PlayerPresentationCornerPolicy.cornerRadius(isPiPRestoringInline: restoringInline())
			)
			return Self(aspect: immersive ? nil : aspect(), offset: drag == 0 ? 0 : drag * 0.18,
						radius: radius)
		}

		static func allocatedInlineSize(_ size: CGSize?, role: PlayerSurfaceRole, fullscreen: Bool) -> CGSize? {
			guard role == .inline, !fullscreen, let size,
				  size.width.isFinite, size.height.isFinite,
				  size.width >= 0, size.height >= 0 else { return nil }
			return size
		}

		static func isCollapsed(_ allocatedSize: CGSize?) -> Bool {
			guard let allocatedSize else { return false }
			return allocatedSize.width == 0 || allocatedSize.height == 0
		}

		func mediaFrame(in bounds: CGRect) -> CGRect {
			guard let aspect, aspect.isFinite, aspect > 0, bounds.width > 0, bounds.height > 0 else {
				return bounds
			}
			let width = min(bounds.width, bounds.height * aspect)
			let height = min(bounds.height, bounds.width / aspect)
			return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
		}
	}

	private final class Plane: UIView {
		weak var seekAccessories: PlayerStageAccessoriesView?

		override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
			if let hit = super.hitTest(point, with: event) {
				return hit === self ? nil : hit
			}
			// Only the media plane may forward into the letterbox inside the viewport.
			guard isUserInteractionEnabled, !isHidden, alpha > 0.01,
				  let seekAccessories else { return nil }
			return seekAccessories.hitTest(seekAccessories.convert(point, from: self), with: event)
		}
	}

	let stage = PlayerStageController()
	private let dismissGate = PresentationDismissGestureGate.ProbeView()
	let interaction = PlayerInteractionController()
	let accessories = PlayerStageAccessoriesView()
	private let plane = Plane()
	private var needsDetach = false
	private var layout = Layout(aspect: nil, offset: 0, radius: 0)
	var fullscreenPanes: DetailSplitPolicy.Panes? {
		didSet {
			guard oldValue != fullscreenPanes else { return }
			stage.fullscreenPanes = fullscreenPanes
			viewIfLoaded?.setNeedsLayout()
		}
	}

	override func loadView() {
		view = Plane()
		dismissGate.isUserInteractionEnabled = false
		view.addSubview(dismissGate)
		view.addSubview(plane)
		addChild(stage)
		plane.addSubview(stage.view)
		stage.view.layer.cornerCurve = .continuous
		stage.view.clipsToBounds = true
		stage.didMove(toParent: self)
		plane.addSubview(accessories)
		plane.seekAccessories = accessories
		addChild(interaction)
		view.addSubview(interaction.view)
		interaction.didMove(toParent: self)
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		let frame = layout.mediaFrame(in: view.bounds)
		if plane.bounds.size != frame.size { plane.bounds.size = frame.size }
		let center = CGPoint(x: frame.midX, y: frame.midY)
		if plane.center != center { plane.center = center }
		if stage.view.frame != plane.bounds { stage.view.frame = plane.bounds }
		let controls = fullscreenPanes?.primary ?? plane.bounds
		if accessories.frame != controls { accessories.frame = controls }
		let hitArea = fullscreenPanes?.primary ?? view.bounds
		if interaction.view.frame != hitArea { interaction.view.frame = hitArea }
	}

	func updateLayout(_ next: Layout, animated: Bool) {
		loadViewIfNeeded()
		let previous = layout
		guard previous.aspect != next.aspect || previous.radius != next.radius || previous.offset != next.offset else { return }
		layout = next
		stage.view.layer.cornerRadius = max(0, next.radius)
		if previous.aspect != next.aspect { view.setNeedsLayout() }
		guard previous.offset != next.offset else { return }
		let transform = CGAffineTransform(translationX: 0, y: next.offset)
		if animated && next.offset == 0 && view.window != nil {
			UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0,
						   options: [.allowUserInteraction, .beginFromCurrentState]) {
				self.plane.transform = transform
			}
		} else {
			plane.layer.removeAnimation(forKey: "transform")
			plane.transform = transform
		}
	}

	func detach() {
		guard needsDetach else { return }
		// Consume this mount before cleanup can reenter detach().
		needsDetach = false
		dismissGate.setHeld(false, policy: .playerTouch)
		interaction.detach()
		accessories.detach()
		stage.detach()
	}
}

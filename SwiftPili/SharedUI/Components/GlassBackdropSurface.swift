import UIKit

/// Background for the iOS 26 `UIGlassEffect`, with an iOS 18 blur fallback. The effect view has no subviews and its
/// frame is synced without animation; constraining content inside a glass `contentView` caused watchdog hangs
/// during rotation and keyboard transitions.
@MainActor
final class GlassBackdropSurface: UIView {
	enum Shape: Equatable {
		case capsule
		case fixed(CGFloat)
	}

	struct Style: Equatable {
		var shape: Shape = .capsule
		var interactive: Bool = false
		var reduceTransparency: Bool = false
		var fallbackBlur: UIBlurEffect.Style = .systemMaterial
		var reducedBackground: UIColor = .secondarySystemBackground
		var fallbackBorderWidth: CGFloat = 0
		var fallbackBorderColor: UIColor? = nil
	}

	private let effectView = UIVisualEffectView(effect: nil)
	private var appliedStyle: Style?
	private var lastLaidOutBounds: CGRect = .zero
	private var lastAppliedShape: Shape?

	override init(frame: CGRect) {
		super.init(frame: frame)
		isUserInteractionEnabled = false
		isAccessibilityElement = false
		accessibilityElementsHidden = true
		backgroundColor = .clear
		clipsToBounds = false

		effectView.isUserInteractionEnabled = false
		effectView.translatesAutoresizingMaskIntoConstraints = true
		effectView.autoresizingMask = []
		effectView.layer.cornerCurve = .continuous
		addSubview(effectView)

		registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
			(surface: GlassBackdropSurface, _) in
			surface.updateBorderColor()
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func apply(_ style: Style) {
		guard appliedStyle != style else { return }
		appliedStyle = style
		lastAppliedShape = nil
		if #available(iOS 26.0, *) {
			switch style.shape {
			case .capsule:
				effectView.cornerConfiguration = .capsule()
			case .fixed(let radius):
				effectView.cornerConfiguration = .corners(radius: .fixed(radius))
			}
			if style.reduceTransparency {
				effectView.effect = nil
				effectView.clipsToBounds = true
				effectView.backgroundColor = style.reducedBackground
				effectView.layer.borderWidth = style.fallbackBorderWidth
			} else {
				let needsNewGlass: Bool
				if let existing = effectView.effect as? UIGlassEffect {
					needsNewGlass = existing.isInteractive != style.interactive
				} else {
					needsNewGlass = true
				}
				if needsNewGlass {
					let glass = UIGlassEffect(style: .regular)
					glass.isInteractive = style.interactive
					effectView.effect = glass
				}
				effectView.clipsToBounds = false
				effectView.backgroundColor = .clear
				effectView.layer.borderWidth = 0
			}
		} else {
			effectView.clipsToBounds = true
			if style.reduceTransparency {
				effectView.effect = nil
				effectView.backgroundColor = style.reducedBackground
			} else {
				effectView.effect = UIBlurEffect(style: style.fallbackBlur)
				effectView.backgroundColor = .clear
			}
			effectView.layer.borderWidth = style.fallbackBorderWidth
		}
		updateBorderColor()
		if !bounds.isEmpty {
			syncEffectGeometry(force: true)
		}
	}

	func syncFrame(to target: CGRect) {
		if frame != target {
			UIView.performWithoutAnimation {
				frame = target
			}
		}
		syncEffectGeometry(force: false)
	}

	private func updateBorderColor() {
		guard let color = appliedStyle?.fallbackBorderColor else {
			effectView.layer.borderColor = nil
			return
		}
		effectView.layer.borderColor = color.resolvedColor(with: traitCollection).cgColor
	}

	private func syncEffectGeometry(force: Bool) {
		let currentBounds = bounds
		let currentShape = appliedStyle?.shape
		guard force || currentBounds != lastLaidOutBounds || currentShape != lastAppliedShape else { return }
		lastLaidOutBounds = currentBounds
		lastAppliedShape = currentShape
		UIView.performWithoutAnimation {
			if effectView.frame != currentBounds {
				effectView.frame = currentBounds
			}
			if #unavailable(iOS 26.0), let shape = currentShape {
				switch shape {
				case .capsule:
					effectView.layer.cornerRadius = min(currentBounds.width, currentBounds.height) / 2
				case .fixed(let radius):
					effectView.layer.cornerRadius = radius
				}
			}
		}
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		syncEffectGeometry(force: false)
	}
}

/// Circular glass button backed by `GlassBackdropSurface` + `.plain()` configuration.
/// Avoids iOS 26 `UIButton.Configuration.glass()`'s heavy button-to-UIMenu procedural morph hitch
/// while keeping the native `UIGlassEffect` look and deferring menu rewrites until dismissal completes.
@MainActor
final class GlassCircleButton: UIButton {
	private let backdrop = GlassBackdropSurface()
	private(set) var isMenuPresented = false
	private var pendingMenuUpdate: (() -> Void)?

	var showsBackdrop = true {
		didSet {
			guard oldValue != showsBackdrop else { return }
			backdrop.isHidden = !showsBackdrop
			if showsBackdrop { backdrop.syncFrame(to: bounds) }
		}
	}

	override init(frame: CGRect) {
		super.init(frame: frame)
		insertSubview(backdrop, at: 0)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func applyGlass(
		symbolName: String?,
		tint: UIColor,
		reduceTransparency: Bool,
		loading: Bool = false
	) {
		backdrop.isHidden = !showsBackdrop
		if showsBackdrop {
			backdrop.apply(.init(
				shape: .capsule,
				interactive: false,
				reduceTransparency: reduceTransparency,
				fallbackBlur: .systemUltraThinMaterial,
				reducedBackground: .secondarySystemGroupedBackground
			))
		}
		var config = UIButton.Configuration.plain()
		config.contentInsets = .zero
		config.baseForegroundColor = tint
		config.showsActivityIndicator = loading
		config.image = loading ? nil : symbolName.flatMap { UIImage(systemName: $0) }
		config.preferredSymbolConfigurationForImage = .init(
			pointSize: UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection).pointSize,
			weight: .semibold
		)
		configuration = config
	}

	func applyOrDeferMenuUpdate(_ update: @escaping () -> Void) {
		if isMenuPresented {
			pendingMenuUpdate = update
		} else {
			pendingMenuUpdate = nil
			update()
		}
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		if subviews.first !== backdrop {
			sendSubviewToBack(backdrop)
		}
		if showsBackdrop {
			backdrop.syncFrame(to: bounds)
		}
	}

	override func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		willDisplayMenuFor configuration: UIContextMenuConfiguration,
		animator: (any UIContextMenuInteractionAnimating)?
	) {
		super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
		isMenuPresented = true
	}

	override func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		willEndFor configuration: UIContextMenuConfiguration,
		animator: (any UIContextMenuInteractionAnimating)?
	) {
		super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
		let finish: @MainActor () -> Void = { [weak self] in
			guard let self else { return }
			self.isMenuPresented = false
			let pending = self.pendingMenuUpdate
			self.pendingMenuUpdate = nil
			pending?()
		}
		if let animator {
			animator.addCompletion { Task { @MainActor in finish() } }
		} else {
			finish()
		}
	}
}

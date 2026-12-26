import Observation
import UIKit

@MainActor
final class NativeTabAccessoryDriver {
	private weak var tabs: UITabBarController?
	private weak var session: AppSceneSession?
	private var account: UInt64 = 0
	private var animated = false
	private var container: RootBottomContainer?
	private var bottom: NSLayoutConstraint?
	private var overlayPadding: CGFloat = 0
	private var revision: UInt64 = 0
	private let allowsNativeAccessory: Bool
	private let active: () -> [DownloadManager.ActiveDownload]

	convenience init() {
		self.init(active: { DownloadManager.shared.active })
	}

	init(allowsNativeAccessory: Bool = true, active: @escaping () -> [DownloadManager.ActiveDownload]) {
		self.allowsNativeAccessory = allowsNativeAccessory
		self.active = active
	}

	func update(on tabs: UITabBarController, session: AppSceneSession, account: UInt64,
				motion: AppMotionPreferences) {
		if self.tabs !== tabs || self.session !== session || self.account != account {
			detach()
			self.tabs = tabs
			self.session = session
			self.account = account
		}
		animated = !motion.reducesGeometry
		refresh()
	}

	func detach() {
		revision &+= 1
		removeContent()
		tabs = nil
		session = nil
	}

	private func removeContent() {
		guard let container else { return }
		self.container = nil
		bottom = nil
		if #available(iOS 26.0, *), allowsNativeAccessory {
			if tabs?.bottomAccessory?.contentView === container {
				tabs?.bottomAccessory = nil
			}
		} else {
			container.removeFromSuperview()
		}
		container.reset()
	}

	private func refresh() {
		guard let tabs, let session else { return }
		revision &+= 1
		let token = revision
		withObservationTracking {
			guard session.isSceneActive else { return }
			let suggestion = session.coordinator.clipboardSuggestion
			let selection = suggestion == nil ? DownloadCapsuleSelection(active: active()) : nil
			guard suggestion != nil || selection != nil else { removeContent(); return }

			let view = container ?? makeContainer()
			let handle = session.accessoryHandler(account: account, suggestion: suggestion)
			let native: Bool
			let inline: Bool
			if #available(iOS 26.0, *), allowsNativeAccessory {
				native = true
				inline = view.traitCollection.tabAccessoryEnvironment == .inline
			} else {
				native = false
				inline = false
			}
			view.configure(target: suggestion?.target, selection: selection, surface: !native,
						   inline: inline, accessibilitySize: view.traitCollection.preferredContentSizeCategory.isAccessibilityCategory,
						   animated: animated, accent: UIColor(AccentStore.shared.semanticAccent),
						   openClipboard: { handle(.openClipboard) },
						   dismissClipboard: { handle(.dismissClipboard) },
						   openDownloads: { handle(.downloads) })
			if #available(iOS 26.0, *), allowsNativeAccessory {
				if tabs.bottomAccessory?.contentView !== view {
					tabs.bottomAccessory = UITabAccessory(contentView: view)
				}
			} else {
				let layout = session.shellLayout(fallbackRegularWidth: tabs.traitCollection.horizontalSizeClass == .regular)
				mountOverlay(view, on: tabs, padding: layout.bottomOverlayPadding)
			}
		} onChange: { [weak self] in
			Task { @MainActor in
				guard let self, self.revision == token else { return }
				self.refresh()
			}
		}
	}

	private func makeContainer() -> RootBottomContainer {
		let view = RootBottomContainer()
		container = view
		var traits: [UITrait] = [UITraitPreferredContentSizeCategory.self, UITraitHorizontalSizeClass.self]
		if #available(iOS 26.0, *), allowsNativeAccessory { traits.append(UITraitTabAccessoryEnvironment.self) }
		view.registerForTraitChanges(traits) { [weak self] (view: RootBottomContainer, _: UITraitCollection) in
			guard self?.container === view else { return }
			self?.refresh()
		}
		return view
	}

	private func mountOverlay(_ view: RootBottomContainer, on tabs: UITabBarController, padding: CGFloat) {
		overlayPadding = padding
		if bottom != nil {
			layoutOverlay()
			return
		}
		view.translatesAutoresizingMaskIntoConstraints = false
		let guide = tabs.view.safeAreaLayoutGuide
		let edge = view.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -padding)
		// Adding a view can synchronously deliver its initial trait changes.
		// Reserve this edge before refresh can re-enter mountOverlay.
		bottom = edge
		tabs.view.addSubview(view)
		guard bottom === edge, container === view else { return }
		NSLayoutConstraint.activate([
			view.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
			view.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
			edge
		])
		layoutOverlay()
	}

	// iOS 18 has no UITabAccessory. The tab bar can be shorter in landscape,
	// hidden on push, or at the top of an iPad window.
	func layoutOverlay() {
		guard let bottom, let tabs, let host = tabs.viewIfLoaded, host.window != nil else { return }
		let bar = tabs.tabBar
		let frame = tabs.isTabBarHidden || bar.isHidden || bar.alpha <= 0 || !bar.isDescendant(of: host)
			? CGRect.null : bar.convert(bar.bounds, to: host)
		let padding = Self.overlayInset(safe: host.safeAreaLayoutGuide.layoutFrame,
										bar: frame, fallback: overlayPadding)
		if abs(bottom.constant + padding) > 0.5 { bottom.constant = -padding }
	}

	static func overlayInset(safe: CGRect, bar: CGRect, fallback: CGFloat) -> CGFloat {
		guard !safe.isEmpty else { return fallback }
		guard !bar.isNull, !bar.isEmpty, bar.minY >= safe.midY,
			  bar.maxY >= safe.maxY - 1, bar.minY <= safe.maxY,
			  bar.maxX > safe.minX, bar.minX < safe.maxX else { return min(16, fallback) }
		return max(0, safe.maxY - bar.minY) + 9
	}
}

final class RootBottomContainer: UIView {
	private var current: RootBottomSurface?
	private var collapsed = DownloadCapsuleCollapseState()
	private var showsSurface = false
	private var selection: DownloadCapsuleSelection?
	private var accent: UIColor = .label
	private var inline = false
	private var accessibilitySize = false
	private var animated = false
	private var openDownloads: (() -> Void)?

	func configure(target: ClipboardLinkTarget?, selection: DownloadCapsuleSelection?, surface: Bool,
				   inline: Bool, accessibilitySize: Bool, animated: Bool, accent: UIColor,
				   openClipboard: @escaping () -> Void, dismissClipboard: @escaping () -> Void,
				   openDownloads: @escaping () -> Void) {
		let layoutChanged = showsSurface != surface || self.inline != inline || self.accessibilitySize != accessibilitySize
		if showsSurface != surface { replace(nil, forceLayout: true) }
		self.showsSurface = surface
		self.animated = animated
		self.inline = inline
		self.accessibilitySize = accessibilitySize
		self.accent = accent
		self.selection = target == nil ? selection : nil
		self.openDownloads = target == nil ? openDownloads : nil
		collapsed.purge(activeIDs: self.selection?.activeIDs ?? [])
		if let target {
			let banner = current as? ClipboardLinkBanner ?? ClipboardLinkBanner(showsSurface: surface)
			banner.configure(target: target, accent: accent, open: { [weak self, weak banner] in
				guard let banner, self?.current === banner else { return }
				openClipboard()
			}, dismiss: { [weak self, weak banner] in
				guard let banner, self?.current === banner else { return }
				dismissClipboard()
			})
			replace(banner, forceLayout: true)
		} else {
			renderDownload(forceLayout: layoutChanged)
		}
	}

	private func renderDownload(forceLayout: Bool = false) {
		guard let selection else { replace(nil, forceLayout: forceLayout); return }
		let id = selection.item.id
		if showsSurface && collapsed.isCollapsed(id) {
			let ring = current as? CollapsedDownloadRing ?? CollapsedDownloadRing()
			ring.configure(selection, accent: accent, animated: animated) { [weak self, weak ring] in
				guard let self, let ring, current === ring, self.selection?.item.id == id else { return }
				collapsed.setCollapsed(false, for: id)
				renderDownload(forceLayout: true)
			}
			replace(ring, forceLayout: forceLayout)
		} else {
			let bar = current as? DownloadProgressCapsule ?? DownloadProgressCapsule(showsSurface: showsSurface)
			bar.configure(selection, accent: accent, inline: inline, accessibilitySize: accessibilitySize,
						  animated: animated, open: { [weak self, weak bar] in
				guard let self, let bar, current === bar, self.selection?.item.id == id else { return }
				if showsSurface {
					collapsed.setCollapsed(true, for: id)
					renderDownload(forceLayout: true)
				}
				openDownloads?()
			}, collapse: { [weak self, weak bar] in
				guard let self, let bar, current === bar, showsSurface, self.selection?.item.id == id else { return }
				collapsed.setCollapsed(true, for: id)
				renderDownload(forceLayout: true)
			})
			replace(bar, forceLayout: forceLayout)
		}
	}

	private func replace(_ next: RootBottomSurface?, forceLayout: Bool = false) {
		let changed = current !== next
		if changed {
			let transition = animated && window != nil && current != nil && next != nil
			current?.removeFromSuperview()
			current = next
			if let next { addSubview(next) }
			if transition {
				let fade = CATransition()
				fade.type = .fade
				fade.duration = AppMotionPolicy.duration(for: .control, reduceMotion: false)
				layer.add(fade, forKey: "accessory")
			}
		}
		if changed || forceLayout {
			invalidateIntrinsicContentSize()
			setNeedsLayout()
		}
	}

	override var intrinsicContentSize: CGSize {
		guard let current else { return .zero }
		if current is CollapsedDownloadRing { return CGSize(width: 36, height: 36) }
		let fit = current.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
		return CGSize(width: ceil(fit.width), height: ceil(fit.height))
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		if current is CollapsedDownloadRing {
			let x = effectiveUserInterfaceLayoutDirection == .rightToLeft ? 0 : bounds.width - 36
			current?.frame = CGRect(x: x, y: bounds.height - 36, width: 36, height: 36)
		} else {
			current?.frame = bounds
		}
	}

	override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
		let hit = super.hitTest(point, with: event)
		return hit === self ? nil : hit
	}

	func reset() {
		animated = false
		layer.removeAnimation(forKey: "accessory")
		replace(nil)
		selection = nil
		openDownloads = nil
		collapsed = DownloadCapsuleCollapseState()
	}
}

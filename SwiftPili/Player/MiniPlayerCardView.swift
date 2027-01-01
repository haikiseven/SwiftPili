import UIKit

final class MiniPlayerCardView: UIView {
	enum Action: Equatable { case restore, close, togglePlayback }

	struct Playback: Equatable {
		let coverURL: String?
		let isPlaying: Bool
		let buffering: Bool

		@MainActor init(session: PlayerSessionState, clock: PlaybackClockState, coverURL: String?, pipActive: Bool) {
			self.coverURL = !session.hasRenderedFirstFrame || pipActive ? coverURL : nil
			isPlaying = session.isPlaying
			buffering = clock.isBuffering && session.playbackIntent == .playing
		}
	}

	struct Configuration: Equatable {
		let owner: PlayerOwnerLease
		let title: String
		let mode: PlayerMode
		let playback: Playback
		let accent: UIColor
		let glassBorder: UIColor
		let cardBorder: UIColor
		let reduceMotion: Bool
		let reducesGeometry: Bool
		let reduceTransparency: Bool
	}

	struct Surface: Equatable {
		let lease: PlayerSurfaceLease
		let generation: Int
		let controller: ObjectIdentifier?
	}

	private let radius = InAppMiniPlayerLayoutPolicy.cornerRadius
	private let nearShadow = CALayer()
	private var cachedShadowBounds: CGRect = .null
	private var cachedShadowPath: CGPath?
	private let content = UIView()
	private let border = CALayer()
	private let landscapeCover = UIImageView()
	private var coverRequest: UIKitCoverPipeline.CoverRequest?
	private var portraitCover: PortraitPagerCoverView?
	private var container: PlayerContainerView?
	private var surface: Surface?
	private let top = CAGradientLayer()
	private let bottom = CAGradientLayer()
	private let restore = UIButton(type: .custom)
	private let spinner = PlayerBufferingView()
	private let live = MiniPlayerCardView.makeLiveBadge()
	private let close = MiniPlayerCardButton(.close)
	private let playback = MiniPlayerCardButton(.playback)
	private let progress = MiniPlayerCardProgress()
	private var configuration: Configuration?
	private var timing: (clock: PlaybackClockState, resolve: (TimeInterval) -> TimeInterval)?
	private var action: ((Action) -> Void)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		isAccessibilityElement = false
		shouldGroupAccessibilityChildren = true
		layer.shadowColor = UIColor.black.cgColor
		layer.shadowOpacity = 0.18
		layer.shadowRadius = 18
		layer.shadowOffset = CGSize(width: 0, height: 10)
		nearShadow.shadowColor = UIColor.black.cgColor
		nearShadow.shadowOpacity = 0.24
		nearShadow.shadowRadius = 6
		nearShadow.shadowOffset = CGSize(width: 0, height: 3)
		layer.addSublayer(nearShadow)
		content.backgroundColor = .black
		content.clipsToBounds = true
		addSubview(content)
		for outline in [content.layer, border] {
			outline.cornerRadius = radius
			outline.cornerCurve = .continuous
			outline.borderWidth = AppStroke.hairlineWidth
		}
		layer.addSublayer(border)
		landscapeCover.isAccessibilityElement = false
		content.addSubview(landscapeCover)
		top.colors = [UIColor.black.withAlphaComponent(0.36).cgColor, UIColor.clear.cgColor]
		bottom.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.42).cgColor]
		content.layer.addSublayer(top)
		content.layer.addSublayer(bottom)
		for button in [restore, close, playback] {
			button.isAccessibilityElement = true
			button.accessibilityTraits.insert(.button)
		}
		restore.accessibilityHint = String(localized: "Double tap to return to player")
		restore.addTarget(self, action: #selector(restoreTapped), for: .touchUpInside)
		close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
		playback.addTarget(self, action: #selector(playbackTapped), for: .touchUpInside)
		content.addSubview(restore)
		content.addSubview(spinner)
		content.addSubview(live)
		content.addSubview(close)
		content.addSubview(playback)
		content.addSubview(progress.bar)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	@objc private func restoreTapped() { action?(.restore) }
	@objc private func closeTapped() { action?(.close) }
	@objc private func playbackTapped() { action?(.togglePlayback) }

	func cancelButtonTracking() {
		for button in [restore, close, playback] where button.isTracking {
			button.cancelTracking(with: nil)
		}
	}

	private static let transitionScale = CGAffineTransform(scaleX: 0.86, y: 0.86)

	static func animateDeparture(_ snapshot: UIView, completion: @escaping () -> Void) {
		snapshot.isUserInteractionEnabled = false
		snapshot.accessibilityElementsHidden = true
		UIView.animate(springDuration: 0.28, bounce: 0.19) {
			snapshot.alpha = 0
			snapshot.transform = transitionScale
		} completion: { _ in completion() }
	}

	func animateEntrance() {
		guard configuration?.reducesGeometry == false, configuration?.reduceMotion == false else { return }
		alpha = 0
		transform = Self.transitionScale
		UIView.animate(springDuration: 0.28, bounce: 0.19, initialSpringVelocity: 0,
					   delay: 0, options: [.allowUserInteraction]) {
			self.alpha = 1
			self.transform = .identity
		}
	}

	func applyDragFeedback(edgeProgress: CGFloat?) {
		let progress = edgeProgress ?? 0
		alpha = 1 - progress * 0.42
		let scale: CGFloat = edgeProgress != nil && configuration?.reducesGeometry == false
			? 1.02 * (1 - progress * 0.06) : 1
		transform = CGAffineTransform(scaleX: scale, y: scale)
	}

	func animateDismissal(direction: InAppMiniPlayerLayoutPolicy.DismissDirection?,
						  completion: @escaping () -> Void) {
		cancelButtonTracking()
		isUserInteractionEnabled = false
		accessibilityElementsHidden = true
		guard configuration?.reducesGeometry == false else { return completion() }
		let scale: CGFloat = direction == nil ? 0.84 : 0.92
		UIView.animate(springDuration: direction == nil ? 0.2 : 0.24, bounce: 0.15,
					   initialSpringVelocity: 0, delay: 0, options: [.beginFromCurrentState]) {
			if let direction { self.center.x += direction.rawValue * (self.bounds.width + 72) }
			self.alpha = 0
			self.transform = CGAffineTransform(scaleX: scale, y: scale)
		} completion: { _ in completion() }
	}

	func configure(_ next: Configuration, surface: Surface?, clock: PlaybackClockState,
				   resolveTime: @escaping (TimeInterval) -> TimeInterval, action: @escaping (Action) -> Void) {
		let previous = configuration
		configuration = next
		timing = (clock, resolveTime)
		self.action = action
		updateSurface(surface)
		syncProgress()
		// Surface and action changes need not invalidate the visible controls.
		guard previous != next else { return }
		if previous?.owner != next.owner {
			spinner.reset()
			cancelButtonTracking()
		}
		accessibilityElementsHidden = false
		restore.accessibilityLabel = next.title.isEmpty ? String(localized: "In-App Mini Player") : next.title
		content.layer.borderColor = next.glassBorder.cgColor
		border.borderColor = next.cardBorder.cgColor
		live.isHidden = next.mode != .live
		close.setMaterial(reduceTransparency: next.reduceTransparency)
		playback.setMaterial(reduceTransparency: next.reduceTransparency)
		playback.setPlayback(isPlaying: next.playback.isPlaying, seekable: next.mode.isSeekable,
							 animated: previous?.owner == next.owner && !next.reducesGeometry)
		spinner.configure(style: .mini, buffering: next.playback.buffering, suppressed: false, speed: nil,
						  reports: false, reduceMotion: next.reduceMotion, accent: next.accent)
		progress.configure(buffering: next.playback.buffering, accent: next.accent, reduceMotion: next.reduceMotion)
		setNeedsLayout()
	}

	private func updateSurface(_ next: Surface?) {
		guard next != surface else { return }
		surface = next
		guard let next else {
			container?.unbind()
			container?.removeFromSuperview()
			container = nil
			return
		}
		let view = container ?? PlayerContainerView()
		if container == nil {
			container = view
			view.isUserInteractionEnabled = false
			view.accessibilityElementsHidden = true
			view.frame = content.bounds
			content.insertSubview(view, aboveSubview: landscapeCover)
		}
		// bind resolves the live controller; its identity only invalidates the previous binding.
		view.bind(generation: next.generation, surfaceLease: next.lease, cornerRadius: radius)
	}

	private func syncProgress() {
		guard window != nil, let timing, let configuration, configuration.mode.isSeekable else {
			progress.reset()
			return
		}
		progress.bind(clock: timing.clock, owner: configuration.owner, resolve: timing.resolve)
	}

	private func syncCover() {
		let size = content.bounds.size
		let url = configuration?.playback.coverURL ?? ""
		let visible = window != nil && !url.isEmpty && size.width > 1 && size.height > 1
		let portrait = size.height > size.width
		landscapeCover.isHidden = !visible || portrait
		if landscapeCover.isHidden, coverRequest != nil {
			UIKitCoverPipeline.cancel(on: landscapeCover, activeRequest: &coverRequest)
		}
		if !visible || !portrait {
			portraitCover?.detach()
			portraitCover?.removeFromSuperview()
			portraitCover = nil
		}
		guard visible else { return }
		let scale = UIKitCoverPipeline.resolvedDisplayScale(for: self)
		if portrait {
			let cover = portraitCover ?? PortraitPagerCoverView()
			if portraitCover == nil {
				portraitCover = cover
				content.insertSubview(cover, belowSubview: landscapeCover)
			}
			cover.frame = content.bounds
			cover.configure(url: url, pageSize: size, budget: size, scale: scale, metadata: nil)
		} else {
			landscapeCover.frame = content.bounds
			let request = UIKitCoverPipeline.request(urlString: url, drawnBox: size, scale: scale)
			UIKitCoverPipeline.apply(to: landscapeCover, request: request,
									 activeRequest: &coverRequest, setsDefaultBackground: false)
		}
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		syncProgress()
		syncCover()
	}

	func reset() {
		cancelButtonTracking()
		layer.removeAllAnimations()
		transform = .identity
		alpha = 1
		isUserInteractionEnabled = true
		accessibilityElementsHidden = true
		configuration = nil
		action = nil
		timing = nil
		updateSurface(nil)
		syncCover()
		progress.reset()
		spinner.reset()
	}

	override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
		if cachedShadowBounds == bounds, let cachedShadowPath {
			return cachedShadowPath.contains(point)
		}
		return UIBezierPath(roundedRect: bounds, cornerRadius: radius).contains(point)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		content.frame = bounds
		let box = content.bounds
		container?.frame = box
		syncCover()
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		nearShadow.frame = bounds
		if cachedShadowBounds != box {
			let path = UIBezierPath(roundedRect: box, cornerRadius: radius).cgPath
			cachedShadowBounds = box
			cachedShadowPath = path
			nearShadow.shadowPath = path
			layer.shadowPath = path
		}
		border.frame = bounds
		top.frame = CGRect(x: 0, y: 0, width: box.width, height: 32)
		bottom.frame = CGRect(x: 0, y: box.height - 36, width: box.width, height: 36)
		CATransaction.commit()

		restore.frame = box
		spinner.bounds.size = spinner.sizeThatFits(box.size)
		spinner.center = CGPoint(x: box.midX, y: box.midY)
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		let width = min(44, box.width)
		let height = min(44, box.height / 2)
		let trailing = rtl ? 0 : box.width - width
		close.rtl = rtl
		playback.rtl = rtl
		close.frame = CGRect(x: trailing, y: 0, width: width, height: height)
		playback.frame = CGRect(x: trailing, y: box.height - height, width: width, height: height)
		let badge = live.sizeThatFits(CGSize(width: max(0, box.width - width - 6), height: box.height))
		live.frame = CGRect(x: rtl ? box.width - badge.width - 6 : 6, y: 6, width: badge.width, height: badge.height)
		progress.layout(in: box, rtl: rtl)
	}
}

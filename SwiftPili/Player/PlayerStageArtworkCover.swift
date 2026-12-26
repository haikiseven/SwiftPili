import Kingfisher
import UIKit

struct PlayerStageCover: Equatable {
	let url: String?
	let viewport: CGSize?
	let portraitImmersive: Bool

	enum Layout: Equatable {
		case fit(CGSize)
		case portrait(page: CGSize, budget: CGSize)
	}

	func layout(in bounds: CGSize) -> Layout? {
		guard let url, !url.isEmpty else { return nil }
		if let viewport, Self.usable(viewport) {
			if portraitImmersive || viewport.height > viewport.width * 1.05 {
				let quantum = PortraitPagingReducer.coverBoxQuantum
				let budget = CGSize(width: (viewport.width / quantum).rounded(.up) * quantum,
									height: (viewport.height / quantum).rounded(.up) * quantum)
				return .portrait(page: viewport, budget: budget)
			}
			return .fit(viewport)
		}
		// Before the stage publishes its viewport, measure the offered box for the fit image only.
		return Self.usable(bounds) ? .fit(bounds) : nil
	}

	static func usable(_ size: CGSize) -> Bool {
		size.width.isFinite && size.height.isFinite && size.width > 1 && size.height > 1
	}
}

@MainActor
final class PlayerStageArtworkCoverView: UIView {
	private let fit = UIImageView()
	private let scrim = UIView()
	private let progress = PlayerBufferingView()
	private var portrait: PortraitPagerCoverView?
	private var cover: PlayerStageCover?
	private var scale: CGFloat = 1
	private var reduceMotion = false
	private var foreground = UIApplication.shared.applicationState != .background
	private var retired = false
	private var progressState: (buffering: Bool, suppressed: Bool, speed: String?, reports: Bool, accent: UIColor)?
	private(set) var request: UIKitCoverPipeline.CoverRequest?

	override init(frame: CGRect) {
		super.init(frame: frame)
		isUserInteractionEnabled = false
		accessibilityElementsHidden = true
		clipsToBounds = true
		backgroundColor = .black
		fit.contentMode = .scaleAspectFit
		scrim.backgroundColor = .black
		addSubview(fit)
		addSubview(scrim)
		addSubview(progress)
		for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willEnterForegroundNotification,
					 UIApplication.didBecomeActiveNotification] {
			NotificationCenter.default.addObserver(self, selector: #selector(activityChanged(_:)), name: name, object: nil)
		}
	}

	required init?(coder: NSCoder) { fatalError() }

	func configure(_ cover: PlayerStageCover, scale: CGFloat, reduceMotion: Bool,
				   buffering: Bool, reports: Bool, display: PlayerLoadingDisplayMode,
				   mode: PlayerMode, speed: Double, accent: UIColor) {
		guard !retired else { return }
		let changed = self.cover != cover || self.scale != scale
		self.cover = cover
		self.scale = scale
		self.reduceMotion = reduceMotion
		if reduceMotion { fit.layer.removeAllAnimations() }
		if changed { syncImages() }
		let suppressed = PlayerBufferingPresentationPolicy.shouldSuppressCenterOverlay(
			isSuppressed: false, compact: false, loadingDisplayMode: display)
		let label = !suppressed && (buffering || progress.isPresented)
			? PlayerBufferingPresentationPolicy.formattedNetworkSpeed(speed, mode: mode) : nil
		progressState = (buffering, suppressed, label, reports, accent)
		syncProgress()
	}

	private func syncProgress() {
		guard foreground, let state = progressState else {
			progress.reset()
			return
		}
		progress.configure(style: .center, buffering: state.buffering, suppressed: state.suppressed, speed: state.speed,
						   reports: state.reports, reduceMotion: reduceMotion, accent: state.accent)
		setNeedsLayout()
	}

	@objc private func activityChanged(_ notice: Notification) {
		setForeground(notice.name != UIApplication.didEnterBackgroundNotification)
	}

	func setForeground(_ active: Bool) {
		guard !retired, foreground != active else { return }
		foreground = active
		syncProgress()
		syncImages()
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		syncImages()
	}

	func detach() {
		retired = true
		NotificationCenter.default.removeObserver(self)
		cover = nil
		progressState = nil
		progress.reset()
		syncImages()
	}

	private func clearFit() {
		guard request != nil else { return }
		UIKitCoverPipeline.cancel(on: fit, activeRequest: &request)
		fit.layer.removeAllAnimations()
	}

	private func clearPortrait() {
		portrait?.detach()
		portrait?.removeFromSuperview()
		portrait = nil
	}

	private func syncImages() {
		guard window != nil, foreground, PlayerStageCover.usable(bounds.size), let cover, let url = cover.url,
			  let layout = cover.layout(in: bounds.size) else {
			clearFit()
			clearPortrait()
			scrim.alpha = 0
			return
		}
		switch layout {
		case .fit(let size):
			clearPortrait()
			scrim.alpha = 0.18
			let next = UIKitCoverPipeline.request(urlString: url, drawnBox: size, displayMode: .entire, scale: scale)
			guard next != request else { return }
			clearFit()
			guard let source = next.url else { return }
			if let duration = ImagePipelinePolicy.fadeSeconds(reduceMotion: reduceMotion) {
				request = next
				fit.kf.setImage(with: source, options: UIKitCoverPipeline.options(for: next) + [.transition(.fade(duration))])
			} else {
				UIKitCoverPipeline.apply(to: fit, request: next, activeRequest: &request, setsDefaultBackground: false)
			}
		case let .portrait(page, budget):
			clearFit()
			scrim.alpha = cover.portraitImmersive ? 0 : 0.12
			let view = portrait ?? PortraitPagerCoverView(frame: bounds)
			if portrait == nil {
				portrait = view
				insertSubview(view, belowSubview: scrim)
			}
			view.configure(url: url, pageSize: page, budget: budget, scale: scale, metadata: nil)
		}
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		fit.frame = bounds
		portrait?.frame = bounds
		scrim.frame = bounds
		progress.bounds.size = progress.sizeThatFits(bounds.size)
		progress.center = CGPoint(x: bounds.midX, y: bounds.midY)
		if let cover, !PlayerStageCover.usable(cover.viewport ?? .zero)
			|| !PlayerStageCover.usable(bounds.size) || (request == nil && portrait == nil) {
			syncImages()
		}
	}
}

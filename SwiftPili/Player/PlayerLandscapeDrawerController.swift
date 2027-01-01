import UIKit

@MainActor
enum PlayerLandscapeDrawerPage {
	case subtitles(player: PlayerViewModel, onClose: (() -> Void)? = nil)
	case danmaku(presentation: DanmakuPresentation, onClose: (() -> Void)? = nil)
	case playlist(player: PlayerViewModel, onClose: (() -> Void)? = nil)
	case chapters(player: PlayerViewModel, onClose: (() -> Void)? = nil)
	case sponsor(player: PlayerViewModel, onClose: (() -> Void)? = nil)
	case danmakuList(player: PlayerViewModel, onClose: (() -> Void)? = nil)
	case enhancement(player: PlayerViewModel, canEdit: () -> Bool, onClose: (() -> Void)? = nil)
	case equalizer(player: PlayerViewModel, presentation: PlayerEqualizerPresentationIdentity,
				   access: ExperimentalAccessReceipt, presentationAdmission: () -> Bool, onClose: (() -> Void)? = nil)

	enum Identity: Equatable {
		case subtitles, playlist, chapters, sponsor, danmakuList, enhancement
		case danmaku(DanmakuPresentation)
		case equalizer(PlayerEqualizerPresentationIdentity, ExperimentalAccessReceipt)
	}

	var identity: Identity {
		switch self {
		case .subtitles: .subtitles
		case .danmaku(let presentation, _): .danmaku(presentation)
		case .playlist: .playlist
		case .chapters: .chapters
		case .sponsor: .sponsor
		case .danmakuList: .danmakuList
		case .enhancement: .enhancement
		case .equalizer(_, let presentation, let access, _, _): .equalizer(presentation, access)
		}
	}

	var player: PlayerViewModel? {
		switch self {
		case .subtitles(let player, _), .playlist(let player, _), .chapters(let player, _), .sponsor(let player, _),
			 .danmakuList(let player, _), .enhancement(let player, _, _), .equalizer(let player, _, _, _, _): player
		case .danmaku: nil
		}
	}
}

@MainActor
final class PlayerLandscapeDrawerController: UIViewController, UIGestureRecognizerDelegate {
	private let backdrop = PlayerDrawerBackdropView(frame: .zero)
	private var settingsHeader: UIStackView?
	private let panel = UIVisualEffectView(effect: nil)
	private let drag = UIPanGestureRecognizer(target: nil, action: nil)
	private weak var startView: UIView?
	private var allowsDownward = false
	private var dragging = false
	private var sign: CGFloat { view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1 }
	private var chrome = PlayerChromeInsets.zero
	private var reduced = false
	private var transitionProgress: CGFloat = 1
	private var presentationAnimator: UIViewPropertyAnimator?
	private var presentationRevision: UInt64 = 0
	private var opaque: Bool?
	private var dismissDrawer: (() -> Void)?
	private var navigation: UINavigationController?
	private var danmaku: DanmakuPanelPage?
	private var playlist: PlaylistDrawerController?
	private weak var player: PlayerViewModel?
	private var identity: PlayerLandscapeDrawerPage.Identity?
	private var revision: UInt64 = 0
	private var cleanup: (() -> Void)?

	override func viewDidLoad() {
		super.viewDidLoad()
		overrideUserInterfaceStyle = .dark
		view.backgroundColor = .clear
		view.addSubview(backdrop)
		view.addSubview(panel)
		panel.clipsToBounds = true
		panel.layer.cornerCurve = .continuous
		panel.layer.cornerRadius = AppRadius.panel
		drag.maximumNumberOfTouches = 1
		drag.delegate = self
		drag.addTarget(self, action: #selector(panned))
		panel.addGestureRecognizer(drag)
	}

	func bind(_ page: PlayerLandscapeDrawerPage, chrome: PlayerChromeInsets,
			  reduced: Bool, opaque: Bool, enhancementRows: [PlayerFormSection]? = nil,
			  dismiss: @escaping () -> Void) {
		loadViewIfNeeded()
		self.chrome = chrome
		self.reduced = reduced
		revision &+= 1
		let token = revision
		let current = { [weak self] in self?.revision == token }
		func guarded(_ action: @escaping () -> Void) -> () -> Void {
			{ if current() { action() } }
		}
		if identity != page.identity || player !== page.player {
			if cleanup != nil { removePage() }
			identity = page.identity
			player = page.player
		}
		dismissDrawer = dismiss
		backdrop.onDismiss = guarded(dismiss)
		if !drag.isEnabled { drag.isEnabled = true }
		if self.opaque != opaque {
			self.opaque = opaque
			panel.layer.borderColor = UIColor(AppStroke.glassBorder(for: .dark)).cgColor
			panel.layer.borderWidth = AppStroke.hairlineWidth
			panel.backgroundColor = opaque ? UIColor(AppFill.card) : .clear
			if opaque {
				panel.effect = nil
			} else if #available(iOS 26.0, *) {
				panel.effect = UIGlassEffect(style: .regular)
				panel.layer.borderWidth = 0
			} else {
				panel.effect = UIBlurEffect(style: .systemUltraThinMaterialDark)
			}
		}
		if cleanup == nil { install(page) }
		let root = navigation?.viewControllers.first
		switch page {
		case .subtitles(_, let close):
			(root as? PlayerSubtitleFormController)?.onClose = guarded(close ?? dismiss)
		case .danmaku(let presentation, let close):
			danmaku?.configure(presentation: presentation, accent: UIColor(AccentStore.shared.badgeFill),
							   onClose: guarded(close ?? dismiss))
		case .playlist(_, let close):
			playlist?.onClose = guarded(close ?? dismiss)
		case .chapters(_, let close):
			(root as? PlayerChapterListController)?.onClose = guarded(close ?? dismiss)
		case .sponsor(_, let close):
			(root as? SponsorBlockPanelController)?.onClose = guarded(close ?? dismiss)
		case .danmakuList(_, let close):
			(root as? DanmakuListController)?.onClose = guarded(close ?? dismiss)
		case .enhancement(let player, let canEdit, let close):
			let form = root as? PlayerSettingsFormController
			form?.onClose = guarded(close ?? dismiss)
			form?.configure(enhancementRows ?? PlayerFormSection.enhancement(player: player),
							overlay: true, canEdit: { current() && canEdit() })
		case .equalizer(let player, let presentation, let access, let admission, let close):
			(root as? PlayerSettingsFormController)?.observeEqualizer(overlay: true, admitted: {
				current() && admission() && player.equalizerPresentationIdentity == presentation
					&& ExperimentalSettingsStore.shared.isCurrentAccess(access)
			}, onClose: guarded(close ?? dismiss), rows: {
				PlayerFormSection.equalizer(player: player, presentation: presentation, access: access)
			})
		}
		navigation?.view.tintColor = .biliAccent
		view.setNeedsLayout()
	}

	private func install(_ page: PlayerLandscapeDrawerPage) {
		let nav: UINavigationController
		switch page {
		case .danmaku(let presentation, _):
			let page = DanmakuPanelPage(presentation: presentation, overlay: true)
			danmaku = page
			panel.contentView.addSubview(page)
			cleanup = { page.detach() }
			return
		case .playlist(let player, _):
			let page = PlaylistDrawerController(player: player)
			playlist = page
			nav = page.makeNavigation(overlay: true)
			cleanup = { page.detach() }
		case .chapters(let player, _):
			let page = PlayerChapterListController(player: player, overlay: true)
			nav = PlayerDrawerNavigation.make(root: page, overlay: true)
			nav.setNavigationBarHidden(true, animated: false)
			cleanup = { page.detach() }
		case .sponsor(let player, _):
			let page = SponsorBlockPanelController(client: SponsorBlockPanelPlayer(vm: player), overlay: true)
			nav = PlayerDrawerNavigation.make(root: page, overlay: true)
			nav.setNavigationBarHidden(true, animated: false)
			cleanup = { page.detach() }
		case .danmakuList(let player, _):
			let list = DanmakuListController(player: player, overlay: true)
			let header = list.makeOverlayHeader()
			settingsHeader = header
			panel.contentView.addSubview(header)
			nav = PlayerDrawerNavigation.make(root: list, overlay: true)
			nav.setNavigationBarHidden(true, animated: false)
			cleanup = { list.detach() }
		case .subtitles(let player, _):
			let form = PlayerSubtitleFormController(player: player, overlay: true)
			let header = form.makeLandscapeHeader(title: String(localized: "Subtitles"))
			settingsHeader = header
			panel.contentView.addSubview(header)
			nav = PlayerDrawerNavigation.make(root: form, overlay: true)
			nav.setNavigationBarHidden(true, animated: false)
			cleanup = { form.detach() }
		case .enhancement, .equalizer:
			let form = PlayerSettingsFormController()
			let title: String
			if case .enhancement = page { title = String(localized: "Video Enhancement") }
			else { title = String(localized: "Equalizer") }
			let header = form.makeLandscapeHeader(title: title)
			settingsHeader = header
			panel.contentView.addSubview(header)
			nav = PlayerDrawerNavigation.make(root: form, overlay: true)
			nav.setNavigationBarHidden(true, animated: false)
			cleanup = { form.detach() }
		}
		navigation = nav
		addChild(nav)
		panel.contentView.addSubview(nav.view)
		nav.didMove(toParent: self)
	}

	private func interruptPresentation() {
		presentationRevision &+= 1
		guard let animator = presentationAnimator else { return }
		presentationAnimator = nil
		let progress = panel.layer.presentation().map { CGFloat($0.opacity) } ?? transitionProgress
		if animator.state == .active { animator.stopAnimation(true) }
		UIView.performWithoutAnimation {
			setTransitionProgress(progress)
			view.layoutIfNeeded()
		}
	}

	func animatePresentation(visible: Bool, duration: TimeInterval, completion: @escaping () -> Void) {
		loadViewIfNeeded()
		interruptPresentation()
		let token = presentationRevision
		let target: CGFloat = visible ? 1 : 0
		view.layoutIfNeeded()
		guard target != transitionProgress, duration.isFinite, duration > 0, UIView.areAnimationsEnabled else {
			UIView.performWithoutAnimation {
				setTransitionProgress(target)
				view.layoutIfNeeded()
			}
			completion()
			return
		}
		let animator = UIViewPropertyAnimator(duration: duration, curve: .easeInOut) { [weak self] in
			guard let self, self.presentationRevision == token else { return }
			self.setTransitionProgress(target, interrupt: false)
			self.view.layoutIfNeeded()
		}
		presentationAnimator = animator
		animator.addCompletion { [weak self] position in
			guard let self, self.presentationRevision == token else { return }
			self.presentationAnimator = nil
			if position == .end { completion() }
		}
		animator.startAnimation()
	}

	func setTransitionProgress(_ progress: CGFloat) {
		setTransitionProgress(progress, interrupt: true)
	}

	private func setTransitionProgress(_ progress: CGFloat, interrupt: Bool) {
		if interrupt, presentationAnimator != nil { interruptPresentation() }
		transitionProgress = min(1, max(0, progress))
		panel.alpha = transitionProgress
		view.setNeedsLayout()
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		let bounds = view.bounds
		backdrop.frame = bounds
		let top = max(10, chrome.top + 8)
		let bottom = max(10, chrome.bottom + 10)
		let trailing = min(bounds.width, max(0, 12 + chrome.horizontal))
		let limit: CGFloat = switch identity {
		case .subtitles: 344
		case .danmaku: 336
		default: 348
		}
		let available = CGSize(width: min(limit, max(0, bounds.width - trailing)),
							   height: max(0, bounds.height - top - bottom))
		let height = danmaku?.sizeThatFits(available).height ?? available.height
		panel.bounds.size = CGSize(width: available.width, height: height)
		let restingX = sign > 0 ? bounds.maxX - trailing - available.width / 2
								: bounds.minX + trailing + available.width / 2
		// Keep the drag transform independent of presentation and the full-screen hit target.
		let travel = reduced ? 0 : sign * (available.width + trailing) * (1 - transitionProgress)
		panel.center = CGPoint(x: restingX + travel,
							   y: bounds.minY + top + available.height / 2)
		var content = panel.bounds
		if let header = settingsHeader {
			let height = min(content.height, header.systemLayoutSizeFitting(
				CGSize(width: content.width, height: 0), withHorizontalFittingPriority: .required,
				verticalFittingPriority: .fittingSizeLevel).height)
			let frames = content.divided(atDistance: height, from: .minYEdge)
			header.frame = frames.slice
			content = frames.remainder
		}
		navigation?.view.frame = content
		danmaku?.frame = panel.bounds
	}

	static func allowsDragStart(x: CGFloat, bounds: CGRect, rtl: Bool) -> Bool {
		(rtl ? bounds.maxX - x : x - bounds.minX) > 20
	}

	func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
		let startPoint = touch.location(in: view)
		guard Self.allowsDragStart(x: startPoint.x, bounds: view.bounds, rtl: sign < 0) else { return false }
		startView = touch.view
		allowsDownward = Self.canBegin(from: touch.view, in: panel, velocity: CGPoint(x: 0, y: 1))
		return allowsDownward || Self.canBegin(from: touch.view, in: panel, velocity: CGPoint(x: 1, y: 0))
	}

	func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
						   shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
		other is UIScreenEdgePanGestureRecognizer
	}

	func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
						   shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
		guard gestureRecognizer === drag, let scroll = other.view as? UIScrollView,
			  scroll.isDescendant(of: panel), startView?.isDescendant(of: scroll) == true else { return false }
		return other === scroll.panGestureRecognizer && scroll.isScrollEnabled
	}

	static func canBegin(from target: UIView?, in panel: UIView, velocity: CGPoint) -> Bool {
		let horizontal = abs(velocity.x) > abs(velocity.y)
		guard (horizontal ? velocity.x > 0 : velocity.y > 0) else { return false }
		var current = target
		while let child = current, child !== panel {
			if child is UIControl && !(child is UIButton) { return false }
			if child is UITextView || child is UISearchBar { return false }
			if let cell = child as? UITableViewCell, cell.isEditing { return false }
			if let table = child as? UITableView, table.isEditing { return false }
			if let collection = child as? UICollectionView, collection.isEditing { return false }
			if let scroll = child as? UIScrollView, scroll.isScrollEnabled {
				if scroll.isDragging || scroll.isDecelerating { return false }
				let inset = scroll.adjustedContentInset
				if horizontal {
					if scroll.alwaysBounceHorizontal ||
						scroll.contentSize.width + inset.left + inset.right > scroll.bounds.width + 0.5 {
						return false
					}
				} else if scroll.contentOffset.y > -inset.top + 0.5 {
					return false
				}
			}
			current = child.superview
		}
		return current === panel
	}

	func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
		guard gestureRecognizer === drag, dismissDrawer != nil else { return false }
		let velocity = drag.velocity(in: view)
		if abs(velocity.y) >= abs(velocity.x), !allowsDownward { return false }
		return Self.canBegin(from: startView, in: panel, velocity: CGPoint(x: sign * velocity.x, y: velocity.y))
	}

	@objc private func panned() {
		let delta = drag.translation(in: view)
		let state = PlayerDrawerDrag(translation: CGSize(width: sign * delta.x, height: delta.y))
		switch drag.state {
		case .began, .changed:
			guard dragging || hypot(delta.x, delta.y) >= 16 else { return }
			dragging = true
			panel.layer.removeAnimation(forKey: "transform")
			panel.transform = CGAffineTransform(translationX: sign * state.offset.width, y: state.offset.height)
		case .ended, .failed, .cancelled:
			let velocity = drag.velocity(in: view)
			let dismiss = drag.state == .ended && (dragging || hypot(delta.x, delta.y) >= 16)
				&& state.shouldDismiss(velocity: CGPoint(x: sign * velocity.x, y: velocity.y))
			dragging = false
			if dismiss {
				dismissDrawer?()
			} else if reduced {
				panel.transform = .identity
			} else {
				UIView.animate(withDuration: 0.24, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0,
							   options: [.allowUserInteraction, .beginFromCurrentState]) {
					self.panel.transform = .identity
				}
			}
		default: break
		}
	}

	private func removePage() {
		interruptPresentation()
		settingsHeader?.removeFromSuperview()
		settingsHeader = nil
		dragging = false
		drag.isEnabled = false
		panel.layer.removeAllAnimations()
		panel.transform = .identity
		cleanup?()
		cleanup = nil
		navigation?.willMove(toParent: nil)
		navigation?.view.removeFromSuperview()
		navigation?.removeFromParent()
		navigation = nil
		playlist = nil
		danmaku?.removeFromSuperview()
		danmaku = nil
	}

	func detach() {
		revision &+= 1
		identity = nil
		player = nil
		dismissDrawer = nil
		backdrop.onDismiss = nil
		drag.isEnabled = false
		panel.layer.removeAllAnimations()
		removePage()
	}
}

import UIKit

@MainActor
class CommentFeedPageController: UIViewController {
	struct Composer {
		let panel: CommentComposerPanelConfiguration
		let source: CommentComposerUploadOwner.SourceIdentity
		let account: UUID
		let expanded: Bool
		let bezelAware: Bool
		let animated: Bool
		let expand: () -> Void
	}

	enum Header {
		case thread(CommentThreadHeader)
		case sheet(CommentSheetListHeader)
	}

	override func viewSafeAreaInsetsDidChange() {
		super.viewSafeAreaInsetsDidChange()
		guard (navigationController as? CommentReplyNavigationController)?.usesPanelWidth == true || isCoverDrawer,
			  let window = view.window else { return }
		// A nested navigation stack may forward the window's side bar to
		// its page even though the whole panel is inside the safe area.
		let insets = view.safeAreaInsets
		var adjustment = additionalSafeAreaInsets
		adjustment.left = max(-window.safeAreaInsets.left, adjustment.left - insets.left)
		adjustment.right = max(-window.safeAreaInsets.right, adjustment.right - insets.right)
		guard additionalSafeAreaInsets != adjustment else { return }
		additionalSafeAreaInsets = adjustment
	}

	let feed = UIKitCommentFeedViewController()
	var unavailableContent: UIContentUnavailableConfiguration? { nil }
	private var bodyView: UIView!
	private(set) var header: UIView?
	private(set) var progress: UIVisualEffectView?
	let dismissArea = UIControl()
	private var onDismissComposer: (() -> Void)?
	private var feedTop: NSLayoutConstraint?
	private var headerSides: (leading: NSLayoutConstraint, trailing: NSLayoutConstraint)?
	private var isCoverDrawer: Bool {
		guard let host = navigationController?.parent,
			  host is CommentDrawerViewController || host is PortraitCommentsDrawerViewController,
			  let window = view.window else { return false }
		return window.traitCollection.shellUsesVerticalBar &&
			DeviceCapability.supportsOrientationLock(for: window)
	}

	private var fillsFoldingPanel: Bool {
		isCoverDrawer || ((navigationController as? CommentReplyNavigationController)?.usesPanelWidth == true &&
			view.usesFoldingDetailLayout)
	}

	private func headerNeedsSideInset() -> Bool {
		#if canImport(UIKit, _version: 9127.0.85)
		if #available(iOS 27.1, *), isCoverDrawer, let header, let window = view.window {
			var band = view.bounds
			band.origin.y = view.safeAreaInsets.top
			band.size.height = max(44, header.bounds.height)
			let frame = view.convert(band, to: window)
			return window.reservedRegions(kind: .occlusion).contains {
				$0.isActive && $0.frame.intersects(frame)
			}
		}
		#endif
		return false
	}
	private var threadLoader: CommentThreadLoader?
	private var visible = false
	private let rootComposer = ObservationBinder<Composer?>()
	private var rootCovered = false
	private(set) var panelActive = true
	private var suppliedBottomInset: CGFloat = 0
	private var bottomInset: CGFloat { resolvedBottomInset(for: feed.config) }

	private func resolvedBottomInset(for config: UIKitCommentFeedConfiguration) -> CGFloat {
		guard config.ignoresBottomSafeArea else { return suppliedBottomInset }
		let natural = max(suppliedBottomInset, view.safeAreaInsets.bottom)
		guard let window = view.window else { return natural }
		// A sheet or companion pane can end above the window's home indicator.
		let safeFrame = view.convert(window.safeAreaLayoutGuide.layoutFrame, from: window)
		return max(natural, min(window.safeAreaInsets.bottom, view.bounds.maxY - safeFrame.maxY))
	}
	private(set) var dock: CommentComposerDockView?
	private var bezelAware = false
	private var toast: NativeToastView?
	private var toastBottom: NSLayoutConstraint?
	private var toastID: UUID?

	func setPanelActive(_ active: Bool) {
		guard panelActive != active else { return }
		panelActive = active
		feed.panelActive = active
		if !active {
			rootComposer.suspend()
			threadLoader?.stop()
		}
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		visible = true
		rootCovered = false
		guard panelActive else { return }
		rootComposer.resume()
		threadLoader?.start()
	}

	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
		collapseComposerUnconditionally()
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		visible = false
		rootCovered = true
		rootComposer.suspend()
		threadLoader?.stop()
		updateThreadPresentation()
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .clear
		if let unavailableContent {
			bodyView = UIContentUnavailableView(configuration: unavailableContent)
		} else {
			addChild(feed)
			bodyView = feed.view
		}
		bodyView.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(bodyView)
		dismissArea.translatesAutoresizingMaskIntoConstraints = false
		dismissArea.isHidden = true
		dismissArea.isAccessibilityElement = false
		dismissArea.addAction(UIAction { [weak self] _ in
			self?.collapseComposerUnconditionally()
		}, for: .touchUpInside)
		view.addSubview(dismissArea)
		NSLayoutConstraint.activate([
			bodyView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			bodyView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			bodyView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
			dismissArea.leadingAnchor.constraint(equalTo: bodyView.leadingAnchor),
			dismissArea.trailingAnchor.constraint(equalTo: bodyView.trailingAnchor),
			dismissArea.topAnchor.constraint(equalTo: bodyView.topAnchor),
			dismissArea.bottomAnchor.constraint(equalTo: bodyView.bottomAnchor),
		])
		if feed.parent === self { feed.didMove(toParent: self) }
	}

	func bindRootComposer(style: UIUserInterfaceStyle, _ derive: @escaping () -> Composer?) -> Composer? {
		var first: Composer?
		var initial = true
		rootComposer.start(initiallySuspended: rootCovered || !panelActive, derive: derive, apply: { [weak self] value, _ in
			if initial { first = value }
			else { self?.applyComposer(value, style: style) }
		})
		initial = false
		defer { first = nil }
		return first
	}

	func apply(config: UIKitCommentFeedConfiguration, environment: CommentFeedEnvironment,
			   header: Header?, locating: Bool, bottomInset: CGFloat,
			   thread: CommentThreadLoader.Input? = nil, composer: Composer? = nil, toast: ToastMessage? = nil) {
		loadViewIfNeeded()
		suppliedBottomInset = max(0, bottomInset)
		if let thread {
			if threadLoader?.matches(thread) != true {
				threadLoader?.stop()
				threadLoader = CommentThreadLoader(thread) { [weak self] in self?.updateThreadPresentation() }
			}
			threadLoader?.update(thread, visible: visible && panelActive)
		} else {
			threadLoader?.stop()
			threadLoader = nil
		}
		updateHeader(header, environment: environment.snapshot)
		guard feed.parent === self else { return }
		render(config, environment: environment, locating: locating)
		updateToast(toast, animated: !environment.snapshot.accessibilityReduceMotion)
		applyComposer(composer, style: environment.snapshot.colorScheme)
	}

	func collapseComposerUnconditionally() {
		dismissArea.isHidden = true
		view.endEditing(true)
		let dismiss = onDismissComposer
		onDismissComposer = nil
		dismiss?()
	}

	func applyComposer(_ composer: Composer?, style: UIUserInterfaceStyle) {
		onDismissComposer = composer?.expanded == true ? composer?.panel.onCollapse : nil
		dismissArea.isHidden = onDismissComposer == nil
		updateComposer(composer, style: style)
		layoutDock()
	}

	private func updateComposer(_ composer: Composer?, style: UIUserInterfaceStyle) {
		guard let composer else {
			dock?.tearDown()
			dock?.removeFromSuperview()
			dock = nil
			return
		}
		let dock = self.dock ?? CommentComposerDockView()
		if self.dock == nil {
			self.dock = dock
			view.addSubview(dock)
		}
		bezelAware = composer.bezelAware
		dock.apply(composer.panel, source: composer.source, session: composer.account, expanded: composer.expanded,
				   horizontal: bezelAware ? CommentComposerDockView.bezelAwareHorizontalPadding : AppSpacing.l,
				   style: style, animated: composer.animated, onExpand: composer.expand)
	}

	private func updateToast(_ message: ToastMessage?, animated: Bool) {
		guard message?.id != toastID else { return }
		toastID = message?.id
		guard let message else {
			toast?.removeFromSuperview()
			toast = nil
			toastBottom = nil
			return
		}
		let badge = toast ?? NativeToastView()
		if toast == nil {
			toast = badge
			badge.translatesAutoresizingMaskIntoConstraints = false
			view.addSubview(badge)
			let bottom = badge.bottomAnchor.constraint(equalTo: view.bottomAnchor)
			toastBottom = bottom
			NSLayoutConstraint.activate([
				bottom, badge.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
				badge.widthAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor, constant: -24),
				badge.widthAnchor.constraint(lessThanOrEqualToConstant: ReadableWidth.feed),
			])
		}
		badge.configure(message)
		if animated, view.window != nil {
			badge.transform = CGAffineTransform(translationX: 0, y: 10)
			UIView.animate(withDuration: 0.3, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
				badge.transform = .identity
			}
		}
	}

	private func layoutDock() {
		guard let dock else {
			toastBottom?.constant = -bottomInset
			return
		}
		var bottom = (bezelAware || isCoverDrawer)
			? CommentComposerDockView.resolvedBottomPadding(ignoresContainerBottomSafeArea: true,
				physicalBottomSafeArea: view.window?.safeAreaInsets.bottom ?? AppWindowMetrics.safeAreaInsets.bottom,
				keyboardEffectiveBottomInset: 0)
			: bottomInset + IPadKeyboardComposerLayout.keyboardBottomSpacing
		if isCoverDrawer {
			let bezelHorizontal = bezelAware ? CommentComposerDockView.bezelAwareHorizontalPadding : AppSpacing.l
			let minBottom = DuoCoverBezelGeometry.minimumBottomOffset(
				horizontalMargin: bezelHorizontal,
				elementCornerRadius: CommentComposerDockView.radius
			)
			bottom = max(bottom, minBottom)
		}
		let fills = fillsFoldingPanel
		if fills && !isCoverDrawer {
			bottom = max(bottom, view.safeAreaInsets.bottom + IPadKeyboardComposerLayout.keyboardBottomSpacing)
		}
		let safe = fills ? view.bounds : view.safeAreaLayoutGuide.layoutFrame
		let width = min(safe.width, ReadableWidth.feed)
		let height = CommentComposerDockView.diameter + bottom
		toastBottom?.constant = -height - 10
		dock.frame = CGRect(x: safe.midX - width / 2, y: view.bounds.maxY - height, width: width, height: height)
		dock.layoutIfNeeded()
	}

	private func updateThreadPresentation() {
		guard threadLoader != nil else { return }
		render(feed.config, environment: feed.hostEnvironment, locating: false)
	}

	private func render(_ config: UIKitCommentFeedConfiguration, environment: CommentFeedEnvironment, locating: Bool) {
		var config = config
		if let threadLoader {
			config.highlightedItemID = threadLoader.highlighted.map(AnyHashableSendable.init)
			config.scrollToItemID = threadLoader.located.map(AnyHashableSendable.init)
		}
		updateProgress(threadLoader?.locating ?? locating, reduceTransparency: environment.snapshot.accessibilityReduceTransparency)
		feed.apply(config: config, environment: environment, externalBottomSafeAreaInset: resolvedBottomInset(for: config))
	}

	private func updateHeader(_ state: Header?, environment: CommentFeedEnvironmentSnapshot) {
		let next: UIView?
		switch state {
		case .thread(let state):
			let thread = header as? NativeCommentThreadHeader ?? NativeCommentThreadHeader()
			thread.update(isWide: state.isWideLayout, anchors: state.anchors,
						  reduceTransparency: environment.accessibilityReduceTransparency,
						  onBack: state.onBack, onClose: state.onClose)
			next = thread
		case .sheet(let state):
			let sheet = header as? NativeCommentSheetHeader ?? NativeCommentSheetHeader()
			state.apply(to: sheet, environment: environment)
			next = sheet
		case nil:
			next = nil
		}
		guard feedTop == nil || next !== header else { return }
		feedTop?.isActive = false
		detachHeader()
		header?.removeFromSuperview()
		headerSides = nil
		header = next
		if let header {
			header.translatesAutoresizingMaskIntoConstraints = false
			view.addSubview(header)
			let leading = header.leftAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leftAnchor)
			let trailing = header.rightAnchor.constraint(equalTo: view.safeAreaLayoutGuide.rightAnchor)
			headerSides = (leading, trailing)
			NSLayoutConstraint.activate([
				header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor), leading, trailing
			])
		}
		feedTop = bodyView.topAnchor.constraint(equalTo: header?.bottomAnchor ?? view.topAnchor)
		feedTop?.isActive = true
	}

	private func detachHeader() {
		(header as? NativeCommentSheetHeader)?.detach()
		(header as? NativeCommentThreadHeader)?.detach()
	}

	private func updateProgress(_ visible: Bool, reduceTransparency: Bool) {
		guard visible else {
			progress?.removeFromSuperview()
			progress = nil
			return
		}
		if progress == nil {
			let badge = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
			badge.isUserInteractionEnabled = false
			badge.clipsToBounds = true
			badge.translatesAutoresizingMaskIntoConstraints = false
			let spinner = UIActivityIndicatorView(style: .medium)
			spinner.transform = CGAffineTransform(scaleX: 0.7, y: 0.7)
			spinner.startAnimating()
			spinner.isAccessibilityElement = false
			let text = UILabel()
			text.text = String(localized: "Locating comment…")
			text.font = .preferredFont(forTextStyle: .caption1)
			text.adjustsFontForContentSizeCategory = true
			text.textColor = .secondaryLabel
			text.numberOfLines = 0
			let row = UIStackView(arrangedSubviews: [spinner, text])
			row.alignment = .center
			row.spacing = 6
			row.translatesAutoresizingMaskIntoConstraints = false
			badge.contentView.addSubview(row)
			view.addSubview(badge)
			NSLayoutConstraint.activate([
				badge.topAnchor.constraint(equalTo: feed.view.safeAreaLayoutGuide.topAnchor, constant: 8),
				badge.centerXAnchor.constraint(equalTo: feed.view.centerXAnchor),
				badge.widthAnchor.constraint(lessThanOrEqualTo: feed.view.widthAnchor, constant: -24),
				row.topAnchor.constraint(equalTo: badge.contentView.topAnchor, constant: 6),
				row.bottomAnchor.constraint(equalTo: badge.contentView.bottomAnchor, constant: -6),
				row.leadingAnchor.constraint(equalTo: badge.contentView.leadingAnchor, constant: 12),
				row.trailingAnchor.constraint(equalTo: badge.contentView.trailingAnchor, constant: -12),
			])
			progress = badge
		}
		progress?.effect = reduceTransparency ? nil : UIBlurEffect(style: .systemUltraThinMaterial)
		progress?.contentView.backgroundColor = reduceTransparency ? .secondarySystemBackground : .clear
	}

	override func viewWillLayoutSubviews() {
		super.viewWillLayoutSubviews()
		// The host already places this panel below the vertical status controls.
		// UIKit can forward the side inset again after a full-screen transition.
		let fills = fillsFoldingPanel
		var insets = fills ? view.safeAreaInsets : .zero
		if headerNeedsSideInset(), let window = view.window {
			insets.left -= window.safeAreaInsets.left
			insets.right -= window.safeAreaInsets.right
		}
		if let sides = headerSides {
			if sides.leading.constant != -insets.left { sides.leading.constant = -insets.left }
			if sides.trailing.constant != insets.right { sides.trailing.constant = insets.right }
		}
		if feed.parent === self { feed.setPanelWidthOverride(fills) }
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		if feed.parent === self { feed.updateBottomInset(bottomInset) }
		layoutDock()
		if let progress { progress.layer.cornerRadius = min(20, progress.bounds.height / 2) }
	}

	func tearDown() {
		rootComposer.stop()
		updateToast(nil, animated: false)
		updateComposer(nil, style: .unspecified)
		visible = false
		threadLoader?.stop()
		threadLoader = nil
		detachHeader()
		progress?.removeFromSuperview()
		progress = nil
		onDismissComposer = nil
		dismissArea.isHidden = true
		feed.tearDown()
	}
}

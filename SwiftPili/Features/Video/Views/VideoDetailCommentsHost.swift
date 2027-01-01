import Observation
import SwiftUI
import UIKit

/// Drawer and side panel use distinct controllers. Only carry a reading position
/// across hosts of the same list, never across sort, refresh or video changes.
@MainActor
final class VideoCommentReadingPosition {
	private weak var feed: UIKitCommentFeedViewController?
	private var lineage: UUID?
	private var wide = false
	private var anchor: UIKitCommentFeedViewController.ReadingAnchor?
	private var viewingThread = false

	func bind(_ next: UIKitCommentFeedViewController, lineage: UUID?, wide: Bool) {
		if self.lineage != lineage { clear() }
		if feed !== next || self.wide != wide {
			next.readingAnchor = anchor
		}
		self.lineage = lineage
		self.wide = wide
		feed = next
	}

	func capture(lineage: UUID?, wide: Bool) {
		guard self.wide != wide, !viewingThread else { return }
		remember(lineage: lineage)
	}

	func captureBeforeThread(lineage: UUID?) {
		remember(lineage: lineage)
		viewingThread = true
	}

	func returnedFromThread() { viewingThread = false }

	private func remember(lineage: UUID?) {
		guard lineage != nil, lineage == self.lineage, let feed, feed.isViewLoaded,
			  feed.readingAnchor == nil else { return }
		guard !feed.collectionView.isTracking, !feed.collectionView.isDecelerating else { return }
		anchor = feed.captureReadingAnchor()
	}

	func restoredID(lineage: UUID?) -> AnyHashableSendable? {
		lineage != nil && self.lineage == lineage ? anchor?.id : nil
	}

	func clear() {
		anchor = nil
		feed?.readingAnchor = nil
		viewingThread = false
	}
}

/// Keep the reply stack mounted while switching between the wide hero and stage.
final class VideoWideCommentsController: UIViewController {
	private let replies = CommentReplyNavigationController()
	private let links = ContentLinkLifetime()
	private let feedback = ContentLinkFeedbackController()
	private let panelBinder = ObservationBinder<PanelConfig?>()
	private var isSynchronizingHostUpdate = false
	private var pendingHostConfig: PanelConfig?
	private var latestDetail: VideoDetailView?
	private lazy var width = view.widthAnchor.constraint(equalToConstant: 0)
	private var bottom: NSLayoutConstraint?
	private var keyboard: NSLayoutConstraint?

	private var panelEdges: (top: NSLayoutConstraint, trailing: NSLayoutConstraint)?

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		if panelBinder.isSuspended {
			panelBinder.resume(forceApply: true)
		}
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		panelBinder.suspend()
	}

	func updatePanelPosition() {
		if let host = view.superview, let panelEdges, let bottom {
			VideoDetailLayoutMetrics.positionPanel(view, in: host, top: panelEdges.top, trailing: panelEdges.trailing, bottom: bottom)
		}
	}

	func mount(in container: UIView) {
		let margin = DetailStageLayout.outerMargin
		view.translatesAutoresizingMaskIntoConstraints = false
		view.clipsToBounds = true
		container.addSubview(view)
		let safe = container.safeAreaLayoutGuide
		let resting = view.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -margin)
		bottom = resting
		let topEdge = view.topAnchor.constraint(equalTo: safe.topAnchor, constant: margin)
		let trailing = view.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -margin)
		panelEdges = (topEdge, trailing)
		topEdge.priority = UILayoutPriority(999)
		let minimum = view.heightAnchor.constraint(
			greaterThanOrEqualToConstant: VideoDetailLayoutMetrics.Canvas.minimumPanelHeight)
		minimum.priority = UILayoutPriority(999.5)
		keyboard = view.bottomAnchor.constraint(equalTo: container.keyboardLayoutGuide.topAnchor,
												constant: -AppSpacing.s)
		NSLayoutConstraint.activate([
			width, resting, topEdge, minimum,
			view.topAnchor.constraint(greaterThanOrEqualTo: safe.topAnchor),
			trailing
		])
		replies.usesPanelWidth = true
		addChild(replies)
		DetailCompanionPanel.embed(replies.view, in: view)
		updatePanelPosition()
		replies.didMove(toParent: self)
	}

	private typealias PanelConfig = (content: CommentReplyContent?, isStage: Bool, isKeyboardDocked: Bool)

	private func applyObservedPanel(_ config: PanelConfig, runAnimation: (@escaping () -> Void) -> Void) {
		guard let current = latestDetail else { return }
		let env = current.environment
		let panelWidth = current.stageGeometry.panelWidth
		let visible = config.isStage
		let widthChanged = abs(width.constant - panelWidth) > 0.5
		if widthChanged { width.constant = panelWidth }
		let keyboardChanged = keyboard?.isActive != config.isKeyboardDocked
		if keyboardChanged {
			keyboard?.isActive = false
			bottom?.isActive = !config.isKeyboardDocked
			keyboard?.isActive = config.isKeyboardDocked
		}
		overrideUserInterfaceStyle = env.colorScheme == .dark ? .dark : .light
		DetailCompanionPanel.style(view, cinematic: env.appSurface == .cinematic, reduced: env.effectiveReduceTransparency)
		for case let page as CommentFeedPageController in replies.viewControllers {
			page.setPanelActive(config.content != nil)
		}
		if let content = config.content {
			replies.apply(CommentReplyStack(
				content: content, reducesMotion: current.motion.reducesGeometry,
				environment: CommentFeedContext().environment(env, coordinator: current.coordinator),
				parentLink: env.contentLinkContext, defersLinks: env.contentLinkDefersToParent,
				threadLinks: links, presentsThreadUndo: true
			))
		}
		let interactive = config.content != nil
		if interactive, config.content?.destination != nil {
			feedback.mount(on: self, notices: env.appNoticeCenter ?? .shared,
						   links: current.coordinator.contentLinks, context: links.capture(), bottomPadding: 64)
		} else { feedback.detach() }
		if !interactive && view.isUserInteractionEnabled { view.endEditing(true) }
		view.isUserInteractionEnabled = interactive
		view.accessibilityElementsHidden = !interactive
		let offset = panelWidth + DetailStageLayout.outerMargin * 2
		let rtl = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
		let hidden = CGAffineTransform(translationX: rtl ? -offset : offset, y: 0)
		let transform = visible || current.motion.reducesGeometry ? CGAffineTransform.identity : hidden
		let targetAlpha: CGFloat = visible ? 1 : 0
		let needsVisualUpdate = widthChanged || keyboardChanged
			|| abs(view.alpha - targetAlpha) > 0.001
			|| view.transform != transform
		guard needsVisualUpdate else { return }
		runAnimation { [weak self] in
			guard let self else { return }
			self.view.alpha = targetAlpha
			self.view.transform = transform
			if widthChanged || keyboardChanged {
				self.view.superview?.layoutIfNeeded()
			}
		}
	}

	func update(_ detail: VideoDetailView, animate: (@escaping () -> Void) -> Void) {
		latestDetail = detail
		updatePanelPosition()
		if !panelBinder.isActive {
			isSynchronizingHostUpdate = true
			pendingHostConfig = nil
			panelBinder.start(initiallySuspended: panelBinder.isSuspended, derive: { [weak self] in
				guard let self, let current = self.latestDetail else { return nil }
				let stage = current.stagePresentation == .stage
				guard stage, current.isActiveVideoRoute, current.isSceneActive,
					  !current.player.isFullscreenPresentationActive else {
					return (nil, stage, false)
				}
				let model = current.viewModel
				_ = model.comments
				_ = model.commentTotal
				_ = model.commentFeedback
				_ = model.commentsClosed
				_ = model.commentsHaveMore
				_ = model.commentSort
				_ = model.isLoadingComments
				_ = model.commentsAwaitingInitialResponse
				_ = model.commentListReceipt
				_ = model.currentCommentSource
				return current.wideCommentPanelConfiguration(model: model)
			}, apply: { [weak self] config, _ in
				guard let self, let config else { return }
				if self.isSynchronizingHostUpdate {
					self.pendingHostConfig = config
				} else {
					self.applyObservedPanel(config, runAnimation: { $0() })
				}
			})
			isSynchronizingHostUpdate = false
			if let config = pendingHostConfig {
				pendingHostConfig = nil
				applyObservedPanel(config, runAnimation: animate)
			}
			return
		}
		guard !panelBinder.isSuspended else { return }
		isSynchronizingHostUpdate = true
		pendingHostConfig = nil
		panelBinder.invalidate(forceApply: true)
		isSynchronizingHostUpdate = false
		if let config = pendingHostConfig {
			pendingHostConfig = nil
			applyObservedPanel(config, runAnimation: animate)
		}
	}

	func detach() {
		panelBinder.stop()
		isSynchronizingHostUpdate = false
		pendingHostConfig = nil
		latestDetail = nil
		view.endEditing(true)
		feedback.detach()
		links.invalidate()
		replies.willMove(toParent: nil)
		replies.retire()
		replies.view.removeFromSuperview()
		replies.removeFromParent()
		panelEdges = nil
		bottom = nil
		keyboard = nil
	}
}

// Outside the wide comments panel, the player stage still owns tap-to-dismiss.
final class VideoDetailComposerDismissScrimView: UIView {
	func update(composer: VideoCommentComposerState?, isActive: Bool) {
		self.composer = isActive ? composer : nil
	}

	weak var composer: VideoCommentComposerState? {
		didSet {
			if oldValue !== composer {
				tap.isEnabled = false
				tap.isEnabled = composer != nil
			}
		}
	}

	private lazy var tap = UITapGestureRecognizer(target: self, action: #selector(dismissComposer))

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear
		isOpaque = false
		tap.isEnabled = false
		addGestureRecognizer(tap)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
		composer?.isExpanded == true && super.point(inside: point, with: event)
	}

	@objc func dismissComposer() {
		guard let composer, composer.isExpanded else { return }
		composer.collapse()
	}
}

enum VideoDetailComposerDismissScrim {
	typealias ScrimView = VideoDetailComposerDismissScrimView
}

@MainActor
private struct CommentSubmissionNavigation {
	let session: ContentLinkContext
	let navigationRevision: UInt64
	let accountRevision: UInt64

	init(lifetime: ContentLinkLifetime, coordinator: AppCoordinator) {
		session = lifetime.capture()
		navigationRevision = coordinator.contentLinkNavigationRevision
		accountRevision = AccountManager.shared.identityRevision
	}

	func isCurrent(in coordinator: AppCoordinator) -> Bool {
		session.isCurrent() && navigationRevision == coordinator.contentLinkNavigationRevision
			&& accountRevision == AccountManager.shared.identityRevision
	}
}

extension VideoDetailErrorController {
	@MainActor
	final class CommentHighlight {
		private var target: Int?
		private var wide = false
		private(set) var task: Task<Void, Never>?

		func cancel() {
			task?.cancel()
			task = nil
			target = nil
		}

		func update(_ next: Int?, wide: Bool, reveal: @escaping @MainActor (Int?) -> Void,
					expire: @escaping @MainActor (Int) -> Void) {
			guard next != target || (next != nil && self.wide != wide) else { return }
			cancel()
			target = next
			self.wide = wide
			task = Task { [weak self] in
				guard !Task.isCancelled, self != nil else { return }
				reveal(next)
				guard let next else { return }
				try? await Task.sleep(for: .milliseconds(2800))
				guard !Task.isCancelled, self?.target == next else { return }
				self?.target = nil
				self?.task = nil
				expire(next)
			}
		}
	}

	static func recoverComments(model: VideoDetailViewModel, requestedVideoID: VideoID) {
		guard model.videoInfo != nil,
			  !model.commentsClosed,
			  model.comments.isEmpty,
			  !model.isLoadingComments,
			  !model.commentsAwaitingInitialResponse,
			  !model.commentsReadyForNavigation,
			  let source = model.ensureCommentSource(for: requestedVideoID),
			  let req = model.prepareCommentRequest(purpose: .initial, from: source) else {
			return
		}
		Task { await model.performCommentRequest(req) }
	}
}

final class VideoDetailToastOverlay: UIView {
	let toast = NativeToastView(effect: nil)
	private var message: ToastMessage?
	private var panelWidth: CGFloat?
	private var immersiveInset: CGFloat?

	override init(frame: CGRect) {
		super.init(frame: frame)
		isUserInteractionEnabled = false
		toast.alpha = 0
		addSubview(toast)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override func layoutSubviews() {
		super.layoutSubviews()
		guard message != nil || toast.alpha > 0.01 else { return }
		let margin = panelWidth == nil ? 0 : DetailStageLayout.outerMargin
		let width = max(0, min(panelWidth ?? bounds.width, bounds.width - margin))
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		let x = rtl ? margin : bounds.width - margin - width
		let bottom = immersiveInset.map { $0 + 132 } ?? margin
		var size = toast.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
		if size.width > width {
			size = toast.systemLayoutSizeFitting(CGSize(width: width, height: 0),
				withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
		}
		let targetCenter = CGPoint(x: x + width / 2, y: bounds.maxY - bottom - size.height / 2)
		if abs(toast.bounds.width - size.width) > 0.5 || abs(toast.bounds.height - size.height) > 0.5 {
			toast.bounds.size = size
		}
		if abs(toast.center.x - targetCenter.x) > 0.5 || abs(toast.center.y - targetCenter.y) > 0.5 {
			toast.center = targetCenter
		}
	}

	func update(_ next: ToastMessage?, panelWidth: CGFloat?, immersiveInset: CGFloat?,
				motion: AppMotionPreferences, animated: Bool) {
		self.panelWidth = panelWidth
		self.immersiveInset = immersiveInset
		setNeedsLayout()
		guard message != next else { return }
		let entering = message == nil
		message = next
		if let next { toast.configure(next) }
		layoutIfNeeded()
		let offset = motion.reducesGeometry ? 0 : toast.bounds.height
		let hidden = CGAffineTransform(translationX: 0, y: offset)
		if entering && toast.layer.animation(forKey: "transform") == nil {
			toast.transform = hidden
		}
		let changes = {
			self.toast.alpha = next == nil ? 0 : 1
			self.toast.transform = next == nil ? hidden : .identity
		}
		let finish: (Bool) -> Void = { [weak self] _ in
			if self?.message == nil { self?.toast.configure(nil) }
		}
		if !animated || window == nil {
			toast.layer.removeAllAnimations()
			UIView.performWithoutAnimation(changes)
			finish(true)
		} else if motion.reducesGeometry {
			let duration = AppMotionPolicy.duration(for: .control, reduceMotion: motion.reduceMotion,
													prefersCrossFade: motion.prefersCrossFade)
			UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut],
						   animations: changes, completion: finish)
		} else {
			UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0,
						   options: .beginFromCurrentState, animations: changes, completion: finish)
		}
	}

	func reset() {
		message = nil
		toast.layer.removeAllAnimations()
		toast.alpha = 0
		toast.transform = .identity
		toast.configure(nil)
	}
}

extension VideoDetailView {
	@discardableResult
	static func compactDrawerChanged(
		_ presented: Bool, presentation: CommentZoomPresentation,
		lifetime: ContentLinkLifetime, composer: VideoCommentComposerState,
		recover: @escaping @MainActor () -> Void
	) -> Task<Void, Never>? {
		guard presentation.isPresented == presented else { return nil }
		guard presented else {
			lifetime.invalidate()
			composer.collapse()
			return nil
		}
		// UIKit reports presentation during an update. Defer model mutations past that update.
		let session = lifetime.capture()
		return Task { @MainActor [weak presentation] in
			guard !Task.isCancelled, presentation?.isPresented == true, session.isCurrent() else { return }
			recover()
		}
	}

	struct CompactCommentsConfiguration {
		let topInset: CGFloat
		let presentation: CommentZoomPresentation
		let destination: () -> CommentReplyContent
		let onPresentationChanged: (Bool) -> Void
		let allowsInteractiveDismissal: Bool
		let onDismissed: () -> Void

		@MainActor
		func drawer(reducesMotion: Bool, interfaceStyle: UIUserInterfaceStyle) -> CommentDrawerConfiguration {
			CommentDrawerConfiguration(
				presentation: presentation, isPresented: presentation.isPresented,
				allowsInteractiveDismissal: allowsInteractiveDismissal,
				reducesMotion: reducesMotion, interfaceStyle: interfaceStyle,
				onPresentationChanged: onPresentationChanged, onDismissed: onDismissed
			)
		}
	}

	var compactCommentsOverlayConfiguration: CompactCommentsConfiguration {
		CompactCommentsConfiguration(
			topInset: lifecycle.hoverSplit?.contentStartOffset ?? playerVideoHeight,
			presentation: lifecycle.commentPresentation,
			destination: { commentReplyRegion(model: viewModel, isWide: false, bottomInset: pagerBottomInset) },
			onPresentationChanged: { isPresented in
				updatePlayerCondensation()
				Self.compactDrawerChanged(
					isPresented, presentation: lifecycle.commentPresentation, lifetime: lifecycle.commentLinkLifetime,
					composer: lifecycle.composer, recover: recoverInitialCommentsIfNeeded
				)
			},
			allowsInteractiveDismissal: lifecycle.showThread == nil,
			onDismissed: resetCommentThreadAfterModalDismissal
		)
	}


	func wideCommentPanelConfiguration(
		model: VideoDetailViewModel
	) -> (content: CommentReplyContent, isStage: Bool, isKeyboardDocked: Bool) {
		(commentReplyRegion(model: model, isWide: true, bottomInset: 0),
		 stagePresentation == .stage, isKeyboardDocked)
	}

	private func commentComposerBar(
		model: VideoDetailViewModel,
		isCompactOverlay: Bool
	) -> VideoDetailCommentComposerBar {
		let requestedID = videoID
		// The editor passes this closure into send synchronously. The response must never
		// recapture navigation from the current screen after the request finishes.
		let submissionNavigation = CommentSubmissionNavigation(lifetime: lifecycle.commentLinkLifetime, coordinator: coordinator)
		let presented = lifecycle.commentPresentation.isPresented
		let stage = isCompactOverlay ? nil : lifecycle.stageController.state
		let navigationIsCurrent: @MainActor () -> Bool = {
			guard submissionNavigation.isCurrent(in: coordinator), isActiveVideoRoute,
				  lifecycle.showThread == nil, !lifecycle.replyPresentation.isPresented, !player.isFullscreen,
				  lifecycle.commentPresentation.isPresented == presented else { return false }
			if isCompactOverlay {
				return presented && !isWideLayout && !showsInRoutePortraitImmersive
			}
			return isWideLayout && lifecycle.stageController.state == stage && stagePresentation == .stage
		}
		return VideoDetailCommentComposerBar(
			composer: lifecycle.composer,
			model: model,
			requestedVideoID: requestedID,
			bezelAware: isCompactOverlay,
			isEditorVisible: {
				guard !player.isFullscreen, AuthManager.shared.isLoggedIn, !model.commentsClosed,
					  lifecycle.showThread == nil else { return false }
				return isCompactOverlay ? !isWideLayout && lifecycle.commentPresentation.isPresented
					: showsWideChrome && stagePresentation == .stage
			},
			isModelCurrent: { viewModel === model && videoID == requestedID && navigationIsCurrent() },
			onRevealPostedComment: { postedRpid, target, model, sourceIsCurrent in
				guard navigationIsCurrent() else { return }
				revealAcceptedComment(
					postedRpid,
					replyingTo: target,
					model: model,
					sourceIsCurrent: sourceIsCurrent
				)
			}
		)
	}

	private func commentReplyRegion(model: VideoDetailViewModel, isWide: Bool, bottomInset: CGFloat) -> CommentReplyContent {
		let target = lifecycle.showThread
		return CommentReplyContent(
			presentation: lifecycle.replyPresentation,
			root: commentRoot(model: model, isWide: isWide, bottomInset: bottomInset),
			destination: target.map { threadDestination($0, isWide: isWide) },
			ownsKeyboardSafeArea: !isWide,
			allowsEmbeddedInteractivePop: isWide,
			onDismissed: { finishCommentThreadDismissal(target?.id) }
		)
	}


	private func threadDestination(_ target: CommentThreadTarget, isWide: Bool) -> CommentReplyDestination {
		let lifetime = lifecycle.commentLinkLifetime.capture()
		let model = viewModel
		let requestedID = videoID
		return CommentReplyDestination(
			target: target,
			header: .init(isWideLayout: isWide, anchors: lifecycle.replyPresentation.anchors,
						  onBack: closeCommentThread, onClose: closeComments),
			upMid: model.videoInfo?.owner.mid,
			retainedStore: lifecycle.composer.threadStore(for: target),
			isCurrent: {
				guard lifetime.isCurrent(), isActiveVideoRoute, !player.isFullscreen,
					  viewModel === model, videoID == requestedID,
					  lifecycle.showThread?.id == target.id, lifecycle.replyPresentation.isPresented,
					  isWide ? stagePresentation == .stage : lifecycle.commentPresentation.isPresented,
					  let source = model.currentCommentSource,
					  source == lifecycle.composer.replyCommentSource,
					  source.aid == target.oid, target.type == 1,
					  model.hasCommentSource(for: requestedID) else { return false }
				return true
			}
		)
	}

	private func commentRoot(model: VideoDetailViewModel, isWide: Bool, bottomInset: CGFloat) -> CommentReplyRoot {
		let source = model.currentCommentSource
		let requestedID = videoID
		let eligible = !player.isFullscreen && AuthManager.shared.isLoggedIn && !model.commentsClosed
		let panelClearance = VideoDetailLayoutMetrics.panelComposerClearance
		let clearance = isWide ? (eligible ? max(120, panelClearance) : panelClearance)
			: (eligible ? 120 : 0) + bottomInset + VideoDetailLayoutMetrics.contentBottomPadding
		let retry: (() -> Void)?
		if isWide { retry = nil } else { retry = { retryDetail() } }
		let list = VideoDetailCommentList(
			model: model,
			requestedID: requestedID,
			highlightedRpid: lifecycle.highlightedCommentRpid,
			scrollToRpid: lifecycle.commentTargetRpid,
			showsHeader: isWide,
			showsInitialVideoSkeletons: !isWide,
			closedTopPadding: isWide ? 40 : 60,
			bottomClearance: clearance,
			showsScrollIndicators: !isWide,
			actions: commentRowActions,
			onRetryUnavailable: retry,
			onRefresh: {
				guard viewModel === model, videoID == requestedID,
					  let activeSource = model.ensureCommentSource(for: requestedID),
					  let request = model.prepareCommentRefresh(from: activeSource) else { return false }
				await model.performCommentRequest(request)
				return false
			},
			onScrollOffsetChange: nil
		)
		let showsToast = !isWide || (showsWideChrome && stagePresentation == .stage && lifecycle.showThread == nil)
		let composer = commentComposerBar(model: model, isCompactOverlay: !isWide)
		let validate = list.linkValidator()
		let lifetime = lifecycle.commentLinkLifetime.capture()
		let position = lifecycle.commentReadingPosition
		let lineage = model.commentListReceipt?.lineage
		let config = list.configuration(cinematic: commentSurface == .cinematic)
		if config.scrollToItemID != nil { position.clear() }
		let root = CommentReplyRoot(
			config: config,
			header: isWide ? nil : commentPageHeader(model: model),
			composer: { composer.configuration(reduceTransparency: commentReduceTransparency, animated: !motion.reducesGeometry) },
			toast: showsToast ? model.toast.flatMap { $0.style == .error ? nil : $0 } : nil,
			linksCurrent: {
				guard lifetime.isCurrent(), !player.isFullscreen, lifecycle.showThread == nil,
					  viewModel === model, validate() else { return false }
				return isWide ? showsWideChrome && stagePresentation == .stage
					: !isWideLayout && lifecycle.commentPresentation.isPresented && !showsInRoutePortraitImmersive
			}
		)
		return CommentReplyRoot(make: root.make, linksCurrent: root.linksCurrent) { page, environment in
			position.bind(page.feed, lineage: lineage, wide: isWide)
			root.update(page, environment)
		}
	}

	func commentPageHeader(model: VideoDetailViewModel) -> CommentSheetListHeader {
		let source = model.currentCommentSource
		let requestedID = videoID
		return CommentSheetListHeader(
			total: model.videoInfo?.stat.reply ?? 0,
			sortSelection: model.commentsClosed ? nil : model.commentSort,
			anchors: lifecycle.commentPresentation.anchors,
			onSelectSort: { sort in
				guard viewModel === model, videoID == requestedID,
					  model.hasCommentSource(for: requestedID), model.currentCommentSource == source,
					  let request = model.prepareCommentSort(sort, from: source) else { return }
				Task { await model.performCommentRequest(request) }
			},
			onClose: closeComments, style: .drawer
		)
	}

	func retryDetail() {
		let revision = lifecycle.partsPage.actionRevision
		let requested = videoID
		let model = viewModel
		lifecycle.partsPage.requests.start(.retry, current: {
			lifecycle.partsPage.actionRevision == revision && isActiveVideoRoute
				&& videoID == requested && viewModel === model
		}) {
			await activateIfNeeded(settlesNavigationAdmission: false)
		}
	}

	var commentRowActions: VideoDetailCommentRowActions {
		VideoDetailCommentRowActions(
			isRouteActive: { isActiveVideoRoute },
			currentVideoID: { videoID },
			reply: { target in
				lifecycle.composer.beginReply(
					to: target,
					aid: viewModel.videoInfo?.aid ?? 0
				)
			},
			openThread: { target in
				openCommentThread(target)
			},
			previewImages: { item in
				guard isActiveVideoRoute else { return }
				lifecycle.partsPage.showPreview(item)
			},
			onCommentCountChanged: {
				syncPortraitFullscreenContext()
			}
		)
	}

	func openComments() {
		let alreadyPresented = lifecycle.commentPresentation.isPresented
		if !alreadyPresented { lifecycle.commentLinkLifetime.invalidate() }
		lifecycle.commentPresentation.cancelPendingAction()
		lifecycle.replyPresentation.cancelPendingAction()
		if isWideLayout { setStagePresentation(.stage) }
		lifecycle.commentPresentation.isPresented = true
		if lifecycle.showThread != nil { lifecycle.replyPresentation.isPresented = true }
		if isWideLayout || alreadyPresented { recoverInitialCommentsIfNeeded() }
	}

	func recoverInitialCommentsIfNeeded() {
		guard isActiveVideoRoute else { return }
		VideoDetailErrorController.recoverComments(model: viewModel, requestedVideoID: videoID)
	}

	func closeComments() {
		lifecycle.commentReadingPosition.clear()
		lifecycle.commentLinkLifetime.invalidate()
		lifecycle.commentPresentation.cancelPendingAction()
		lifecycle.replyPresentation.cancelPendingAction()
		lifecycle.composer.collapse()
		if lifecycle.commentPresentation.isPresented {
			lifecycle.commentPresentation.isPresented = false
		} else {
			let threadID = lifecycle.showThread?.id
			lifecycle.replyPresentation.dismissThenPerform { finishCommentThreadDismissal(threadID) }
		}
	}

	func resetCommentThreadAfterModalDismissal() {
		guard !lifecycle.commentPresentation.isPresented else { return }
		lifecycle.commentReadingPosition.clear()
		lifecycle.commentLinkLifetime.invalidate()
		updatePlayerCondensation()
		lifecycle.replyPresentation.cancelPendingAction()
		lifecycle.replyPresentation.isPresented = false
		lifecycle.showThread = nil
		lifecycle.composer.replyCommentSource = nil
		lifecycle.replyPresentation.anchors.sourceProvider = nil
	}

	func openCommentThread(_ target: CommentThreadTarget) {
		guard let source = viewModel.currentCommentSource,
			  source.aid == target.oid, target.type == 1 else { return }
		lifecycle.commentReadingPosition.captureBeforeThread(lineage: viewModel.commentListReceipt?.lineage)
		lifecycle.commentPresentation.cancelPendingAction()
		lifecycle.replyPresentation.cancelPendingAction()
		lifecycle.commentLinkLifetime.invalidate()
		coordinator.contentLinks.cancel()
		lifecycle.composer.collapse()
		lifecycle.replyPresentation.anchors.sourceProvider = { nil }
		lifecycle.composer.replyCommentSource = source
		lifecycle.showThread = target
		lifecycle.replyPresentation.isPresented = true
	}

	func closeCommentThread() {
		lifecycle.commentPresentation.cancelPendingAction()
		lifecycle.replyPresentation.cancelPendingAction()
		let threadID = lifecycle.showThread?.id
		lifecycle.replyPresentation.dismissThenPerform { finishCommentThreadDismissal(threadID) }
	}

	func finishCommentThreadDismissal(_ threadID: CommentThreadTarget.Identity?) {
		guard !lifecycle.replyPresentation.isPresented, lifecycle.showThread?.id == threadID else { return }
		lifecycle.commentReadingPosition.returnedFromThread()
		if threadID != nil { lifecycle.commentLinkLifetime.invalidate() }
		lifecycle.showThread = nil
		lifecycle.composer.replyCommentSource = nil
		lifecycle.replyPresentation.anchors.sourceProvider = nil
	}

	func revealAcceptedComment(
		_ postedRpid: Int,
		replyingTo target: CommentResult.CommentItem?,
		model: VideoDetailViewModel,
		sourceIsCurrent: () -> Bool
	) {
		guard sourceIsCurrent(), isActiveVideoRoute,
			  let source = model.currentCommentSource else { return }
		openComments()
		if let target {
			let root = model.comments.first(where: { $0.rpid == target.rpid }) ?? target
			openCommentThread(CommentThreadTarget(
				oid: source.aid, type: 1, root: root, highlightRpid: postedRpid
			))
		} else if model.comments.contains(where: { $0.rpid == postedRpid }) {
			lifecycle.commentTargetRpid = postedRpid
		}
	}

	func makePortraitCommentsRequest() -> PortraitCommentsRequest {
		let model = viewModel
		let requestedID = videoID
		let coordinator = coordinator
		return PortraitCommentsRequest(
			model: model,
			requestedVideoID: requestedID,
			coordinator: coordinator,
			isRouteActive: {
				isActiveVideoRoute && videoID == requestedID && viewModel === model
			},
			composer: lifecycle.composer,
			onNavigateRoute: { route in
				if player.isFullscreen { player.exitFullscreen() }
				coordinator.navigate(to: route)
			},
			onCommentPosted: {
				syncPortraitFullscreenContext()
			},
			onCommentCountChanged: {
				syncPortraitFullscreenContext()
			},
			onRetryUnavailable: retryDetail
		)
	}
}

@MainActor
enum PortraitFullscreenCommentsSheet {
	static let defaultCompactHeightFraction = PortraitCommentsDrawerViewController.compactHeightFraction

	@MainActor @Observable
	final class DrawerState {
		let portraitDrawer = PortraitCommentsDrawerController()
		let commentPresentation = CommentZoomPresentation()
		let replyPresentation = CommentZoomPresentation()
		let commentLinkLifetime = ContentLinkLifetime()
		let threadLinks = ContentLinkLifetime()
		let rootLinks = ContentLinkLifetime()
		let preview = CommentPagePreview()
		@ObservationIgnored weak var host: PortraitCommentsDrawerViewController?
		@ObservationIgnored private var pendingRoute: (key: Int, route: Route)?
		var showThread: CommentThreadTarget?
		var commentTargetRpid: Int?
		var highlightedCommentRpid: Int?
		var isFeedActivated = false

		func queue(_ route: Route, for key: Int) {
			pendingRoute = (key, route)
		}

		func cancelNavigation() { pendingRoute = nil }

		func takeRoute(for key: Int) -> Route? {
			defer { pendingRoute = nil }
			guard pendingRoute?.key == key else { return nil }
			return pendingRoute?.route
		}
	}

	@MainActor
	final class NativeMount {
		let controller = PortraitCommentsDrawerViewController()
		private let feedback = ContentLinkFeedbackController()
		private let replyFeedback = ContentLinkFeedbackController()
		private var rootLinks: ContentLinkLifetime { state.rootLinks }
		private var linksActive = false
		private let session = DrawerSession()
		private var state = DrawerState()
		private var client: PortraitCommentPage?
		private var environment = AppServiceEnvironment()
		private var noticeCenter: AppNoticeCenter?
		private var shown = false
		private let renderBinder = ObservationBinder<Void>()
		private var retired = false

		func mount(in parent: UIViewController, container: UIView) {
			guard !retired, controller.parent == nil else { return }
			parent.addChild(controller)
			controller.view.frame = container.bounds
			controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
			container.addSubview(controller.view)
			controller.didMove(toParent: parent)
			controller.addChild(feedback)
			feedback.view.frame = controller.view.bounds
			feedback.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
			controller.view.addSubview(feedback.view)
			feedback.didMove(toParent: controller)
			refresh()
		}

		private func endLinks() {
			replyFeedback.detach()
			feedback.update(nil)
			guard linksActive else { return }
			linksActive = false
			rootLinks.deactivate()
			client?.coordinator.contentLinks.cancel(lifetimeID: rootLinks.id)
		}

		func update(request: PortraitCommentsRequest, isPresented: Bool, contentKey: Int,
					environment: AppServiceEnvironment, reducesGeometry: Bool,
					notices: AppNoticeCenter? = nil,
					onRequestDismiss: @escaping @MainActor () -> Void,
					onDismissed: @escaping @MainActor () -> Void) {
			guard !retired else { return }
			if let client, client.contentKey != contentKey || client.model !== request.model
				|| client.composer !== request.composer || client.coordinator !== request.coordinator {
				endLinks()
				session.detach()
				state = DrawerState()
			}
			shown = isPresented
			self.environment = environment
			noticeCenter = notices
			client = PortraitCommentPage(
				state: state, request: request,
				presented: { [weak self, weak state] in
					guard let self, self.state === state else { return false }
					return self.shown
				},
				requestDismiss: { [weak self, weak state] in
					guard let self, self.state === state, self.shown, !self.retired else { return }
					self.shown = false
					self.endLinks()
					self.session.stop()
					onRequestDismiss()
				},
				contentKey: contentKey, onDismissed: onDismissed,
				cinematic: environment.appSurface == .cinematic,
				reduceTransparency: environment.effectiveReduceTransparency,
				reducesGeometry: reducesGeometry, horizontalSizeClass: environment.horizontalSizeClass
			)
			refresh()
		}

		static func noticeCenterForPage(_ injected: AppNoticeCenter?, values: AppServiceEnvironment) -> AppNoticeCenter {
			injected ?? values.appNoticeCenter ?? .shared
		}

		private func refresh() {
			guard !retired, client != nil else { return }
			if !shown {
				if renderBinder.isActive, !renderBinder.isSuspended {
					renderBinder.invalidate(forceApply: true)
					renderBinder.suspend()
				}
				return
			}
			if renderBinder.isActive {
				if renderBinder.isSuspended {
					renderBinder.resume(forceApply: true)
				} else {
					renderBinder.invalidate(forceApply: true)
				}
				return
			}
			renderBinder.start(derive: { [weak self] in
				guard let self, !self.retired, let client = self.client else { return }
				_ = AccentStore.shared.contentTint
				_ = client.isRouteActive()
				_ = client.isContainerPresented
				_ = client.isFeedActivated
				_ = client.showThread
				_ = client.replyPresentation.isPresented
				_ = client.composer.isExpanded
				_ = client.composer.presentation.isExpanded
				_ = client.composer.focus.command
				let model = client.model
				_ = model.comments
				_ = model.commentTotal
				_ = model.commentFeedback
				_ = model.commentsClosed
				_ = model.commentsHaveMore
				_ = model.commentSort
				_ = model.isLoadingComments
				_ = model.commentsAwaitingInitialResponse
				_ = model.currentCommentSource
				_ = model.commentListReceipt
				_ = client.coordinator.contentLinks.presentation
				_ = LocalContentFilterStore.shared.revision
				_ = LocalContentFilterStore.shared.collapseFilteredComments
				_ = BlocklistManager.shared.isEnabled
				_ = BlocklistManager.shared.blockedMids.count
				_ = CommentAIFilterEngine.shared.isEnabled
				if CommentAIFilterEngine.shared.isEnabled {
					_ = CommentAIFilterEngine.shared.refinementVersion
				}
			}, apply: { [weak self] _, _ in
				guard let self, !self.retired, let client = self.client else { return }
				var values = self.environment
				let style: UIUserInterfaceStyle = values.colorScheme == .dark ? .dark : .light
				self.controller.overrideUserInterfaceStyle = style
				self.controller.view.tintColor = AccentStore.shared.contentTint.map { UIColor($0) }
				let active = self.shown && self.controller.parent != nil && client.isRouteActive()
				if active {
					if !self.linksActive {
						self.rootLinks.activate()
						self.linksActive = true
					}
					let scope = self.rootLinks.capture().guarded(by: {
						client.isContainerPresented && client.isRouteActive()
					})
					let origin = self.environment.contentLinkContext?.joining(scope, presentsFeedback: true) ?? scope
					values.contentLinkContext = origin
					let upstream = self.environment.openURL
					let links = client.coordinator.contentLinks
					let lifetimeID = self.rootLinks.id
					values.openURL = OpenURLAction { url in
						guard origin.isCurrent() else { return .discarded }
						links.cancel(lifetimeID: lifetimeID)
						upstream(url)
						return .handled
					}
				} else if self.linksActive {
					self.endLinks()
				}
				self.session.render(client, in: self.controller, values: values,
									style: style,
									reduceMotion: self.environment.effectiveReduceMotion)
				guard active, self.controller.parent != nil, client.isContainerPresented, client.isFeedActivated,
					  let origin = values.contentLinkContext, origin.isCurrent() else {
					if self.replyFeedback.parent != nil { self.replyFeedback.detach() }
					self.feedback.update(nil)
					return
				}
				if client.showThread != nil, client.replyPresentation.isPresented {
					self.feedback.update(nil)
					let thread = origin.joining(self.state.threadLinks.capture(), presentsFeedback: true)
					self.replyFeedback.mount(on: self.controller, notices: Self.noticeCenterForPage(self.noticeCenter, values: values),
											 links: client.coordinator.contentLinks, context: thread, bottomPadding: 64)
				} else {
					if self.replyFeedback.parent != nil { self.replyFeedback.detach() }
					self.feedback.update(ContentLinkFeedback(controller: client.coordinator.contentLinks,
						scopeID: self.rootLinks.id, bottomPadding: 0, reducesMotion: client.reducesGeometry))
				}
			})
		}

		func tearDown() {
			guard !retired else { return }
			retired = true
			renderBinder.stop()
			shown = false
			endLinks()
			if feedback.parent != nil {
				feedback.willMove(toParent: nil)
				feedback.viewIfLoaded?.removeFromSuperview()
				feedback.removeFromParent()
			}
			session.detach()
			controller.willMove(toParent: nil)
			controller.teardown()
			controller.viewIfLoaded?.removeFromSuperview()
			controller.removeFromParent()
			client = nil
			noticeCenter = nil
			environment = AppServiceEnvironment()
		}
	}

	@MainActor
	final class DrawerSession {
		private var sheet: PortraitCommentPage?
		private var generation: UInt64 = 0
		private var activation: Task<Void, Never>?
		private var cleanup: Task<Void, Never>?
		private let highlight = VideoDetailErrorController.CommentHighlight()
		private let signalsBinder = ObservationBinder<Signals?>()

		struct Signals: Equatable {
			let source: VideoDetailViewModel.CommentSource?
			let count: Int
			let expanded: Bool
			let seek: TimeInterval?

			func deliverChanges(from old: Signals?, expand: () -> Void,
								notifyCount: () -> Void, seekChanged: (TimeInterval?) -> Void) {
				guard let old else { return }
				if expanded && !old.expanded { expand() }
				if count != old.count { notifyCount() }
				if seek != old.seek { seekChanged(seek) }
			}
		}

		private weak var mounted: DrawerState?

		fileprivate func render(_ next: PortraitCommentPage, in page: PortraitCommentsDrawerViewController,
					values: AppServiceEnvironment, style: UIUserInterfaceStyle, reduceMotion: Bool) {
			mounted = next.state
			next.state.host = page
			update(next, target: next.commentTargetRpid)
			let shown = next.isPresented
			let stack = shown && next.isFeedActivated ? CommentReplyStack(
				content: next.commentContent, reducesMotion: next.reducesGeometry,
				environment: CommentFeedContext().environment(values, coordinator: next.coordinator),
				parentLink: values.contentLinkContext, defersLinks: values.contentLinkDefersToParent,
				threadLinks: next.state.threadLinks, presentsThreadUndo: true
			) : nil
			page.update(.init(
				isPresented: shown, contentKey: next.contentKey, interfaceStyle: style,
				reducesMotion: reduceMotion, drawerController: next.portraitDrawer,
				allowsInteractiveDismissal: next.showThread == nil,
				onRequestBindingDismiss: next.requestDismiss,
				onDismissed: { [weak self] in
					guard self?.mounted === next.state, !next.isPresented else { return }
					let route = next.state.takeRoute(for: next.contentKey)
					next.onDismissed()
					if let route, next.isRouteActive() { next.request.onNavigateRoute(route) }
				}
			), stack: stack)
		}

		func detach() {
			stop()
			mounted?.cancelNavigation()
			mounted?.host = nil
			mounted = nil
		}

		private func update(_ next: PortraitCommentPage, target: Int?) {
			guard next.isPresented else { stop(); return }
			if let old = sheet, old.contentKey != next.contentKey || old.model !== next.model
				|| old.composer !== next.composer {
				stop()
			}
			let opening = sheet == nil
			sheet = next
			if opening {
				next.state.cancelNavigation()
				let token = generation
				let pendingCleanup = cleanup
				cleanup = nil
				activation = Task { [weak self] in
					await pendingCleanup?.value
					guard let current = self?.current(token) else { return }
					current.commentLinkLifetime.invalidate()
					current.commentPresentation.isPresented = true
					self?.observe(token)
					if current.isRouteActive() {
						VideoDetailErrorController.recoverComments(
							model: current.model, requestedVideoID: current.requestedVideoID
						)
					}
					// Let the drawer start moving before sizing the first cells.
					try? await Task.sleep(for: .milliseconds(25))
					guard !Task.isCancelled, let active = self?.current(token) else { return }
					active.isFeedActivated = true
				}
			}
			highlight.update(target, wide: false, reveal: { [weak self] id in
				self?.sheet?.highlightedCommentRpid = id
			}, expire: { [weak self] id in
				guard let current = self?.sheet, current.commentTargetRpid == id else { return }
				current.highlightedCommentRpid = nil
				current.commentTargetRpid = nil
			})
		}

		private func current(_ token: UInt64) -> PortraitCommentPage? {
			guard generation == token, let sheet, sheet.isPresented else { return nil }
			return sheet
		}

		private func observe(_ token: UInt64) {
			signalsBinder.start(derive: { [weak self] in
				guard let page = self?.current(token) else { return nil }
				return Signals(
					source: page.model.currentCommentSource,
					count: page.model.commentTotal,
					expanded: page.composer.isExpanded,
					seek: PlayerViewModel.shared.pendingSeekTarget
				)
			}, apply: { [weak self] signals, old in
				guard let self, let signals, let page = self.current(token) else { return }
				let previous = old ?? nil
				if previous == nil || previous?.source != signals.source {
					page.handleCommentSourceChange(signals.source)
				}
				guard page.isRouteActive() else { return }
				signals.deliverChanges(from: previous, expand: {
					if page.isContainerPresented { page.portraitDrawer.setExpanded(true) }
				}, notifyCount: { page.request.onCommentCountChanged() },
				   seekChanged: page.handleObservedSeekTargetChange)
			})
		}

		func stop() {
			guard let old = sheet else { return }
			generation &+= 1
			signalsBinder.stop()
			activation?.cancel()
			activation = nil
			highlight.cancel()
			sheet = nil
			old.state.preview.dismiss()
			old.commentLinkLifetime.invalidate()
			cleanup = Task { @MainActor in old.cleanupOnDismiss() }
		}
	}
}

@MainActor
fileprivate struct PortraitCommentPage {
	let state: PortraitFullscreenCommentsSheet.DrawerState
	let request: PortraitCommentsRequest
	let presented: @MainActor () -> Bool
	let requestDismiss: @MainActor () -> Void
	let contentKey: Int
	let onDismissed: @MainActor () -> Void
	let cinematic: Bool
	let reduceTransparency: Bool
	let reducesGeometry: Bool
	let horizontalSizeClass: UserInterfaceSizeClass?
	var isPresented: Bool { presented() }
	var portraitDrawer: PortraitCommentsDrawerController { state.portraitDrawer }
	var commentPresentation: CommentZoomPresentation { state.commentPresentation }
	var replyPresentation: CommentZoomPresentation { state.replyPresentation }
	var commentLinkLifetime: ContentLinkLifetime { state.commentLinkLifetime }
	var model: VideoDetailViewModel { request.model }
	var requestedVideoID: VideoID { request.requestedVideoID }
	var coordinator: AppCoordinator { request.coordinator }
	var isRouteActive: @MainActor () -> Bool { request.isRouteActive }
	var composer: VideoCommentComposerState { request.composer }
	var showThread: CommentThreadTarget? {
		get { state.showThread }
		nonmutating set { state.showThread = newValue }
	}
	var commentTargetRpid: Int? {
		get { state.commentTargetRpid }
		nonmutating set { state.commentTargetRpid = newValue }
	}
	var highlightedCommentRpid: Int? {
		get { state.highlightedCommentRpid }
		nonmutating set { state.highlightedCommentRpid = newValue }
	}
	var isFeedActivated: Bool {
		get { state.isFeedActivated }
		nonmutating set { state.isFeedActivated = newValue }
	}

	var isContainerPresented: Bool {
		isPresented && portraitDrawer.isPresented
	}

	private var isComposerEligible: Bool {
		AuthManager.shared.isLoggedIn && !model.commentsClosed
	}

	private var usesRegularPadFormSheet: Bool {
		guard DeviceCapability.supportsPadFormSheetPresentation else { return false }
		let windowClass = AppWindowMetrics.current?.traitCollection.horizontalSizeClass ?? .unspecified
		if windowClass != .unspecified {
			return windowClass == .regular
		}
		return horizontalSizeClass == .regular
	}

	func cleanupOnDismiss() {
		isFeedActivated = false
		highlightedCommentRpid = nil
		commentTargetRpid = nil
		commentPresentation.isPresented = false
		replyPresentation.cancelPendingAction()
		replyPresentation.isPresented = false
		if isRouteActive() {
			if let showThread { finishCommentThreadDismissal(showThread.id) }
			composer.collapse()
		}
	}

	var commentContent: CommentReplyContent {
		let target = showThread
		return .init(presentation: replyPresentation, root: commentList(model: model),
					 destination: target.map { threadDestination($0, model: model) },
					 ownsKeyboardSafeArea: false, allowsEmbeddedInteractivePop: true,
					 onDismissed: { finishCommentThreadDismissal(target?.id) })
	}


	func handleCommentSourceChange(_ source: VideoDetailViewModel.CommentSource?) {
		composer.collapseImmediatelyIfSourceCleared(source)
		if let showThread,
		   showThread.type != 1
			|| showThread.oid != source?.aid
			|| composer.replyCommentSource != source {
			replyPresentation.cancelPendingAction()
			replyPresentation.isPresented = false
			self.showThread = nil
			composer.replyCommentSource = nil
			replyPresentation.anchors.sourceProvider = nil
		}
	}

	func handleObservedSeekTargetChange(_ target: TimeInterval?) {
		let player = PlayerViewModel.shared
		guard target != nil,
			  commentPresentation.isPresented,
			  player.mode.isSeekable,
			  player.currentURL != nil,
			  player.hasRenderedFirstFrame,
			  player.lastSeekRequest != nil else { return }
		revealVideoAfterTimestampSeek()
	}

	func revealVideoAfterTimestampSeek() {
		composer.collapse()
		state.host?.viewIfLoaded?.endEditing(true)
		portraitDrawer.setExpanded(false)
	}

	func portraitCommentSheetHeader(model: VideoDetailViewModel) -> CommentSheetListHeader {
		let count = model.videoInfo != nil ? max(model.commentTotal, model.videoInfo?.stat.reply ?? 0) : 0
		let source = model.currentCommentSource
		return CommentSheetListHeader(
			total: count,
			sortSelection: model.videoInfo != nil && !model.commentsClosed ? model.commentSort : nil,
			anchors: commentPresentation.anchors,
			onSelectSort: { sort in
				guard isRouteActive(), model.hasCommentSource(for: requestedVideoID),
					  model.currentCommentSource == source,
					  let request = model.prepareCommentSort(sort, from: source) else { return }
				Task { await model.performCommentRequest(request) }
			},
			onClose: dismissCommentSheet, style: .portrait(compact: true)
		)
	}

	func threadDestination(
		_ target: CommentThreadTarget,
		model: VideoDetailViewModel
	) -> CommentReplyDestination {
		let lifetime = commentLinkLifetime.capture()
		return CommentReplyDestination(
			target: target,
			header: .init(isWideLayout: usesRegularPadFormSheet, anchors: replyPresentation.anchors,
						  onBack: closeCommentThread, onClose: dismissCommentSheet),
			upMid: model.videoInfo?.owner.mid, retainedStore: composer.threadStore(for: target),
			onAvatarTap: { mid in
				navigateFromSheet(to: .userSpace(mid))
			},
			onComposerExpansionChanged: { expanded in
				if expanded && isContainerPresented { portraitDrawer.setExpanded(true) }
			},
			isCurrent: {
				lifetime.isCurrent() && isRouteActive() && isContainerPresented
					&& commentPresentation.isPresented && replyPresentation.isPresented
					&& showThread?.id == target.id && composer.replyCommentSource == model.currentCommentSource
			},
			openLink: openSheetURL
		)
	}

	func commentList(model: VideoDetailViewModel) -> CommentReplyRoot {
		let source = model.currentCommentSource
		let eligible = AuthManager.shared.isLoggedIn && !model.commentsClosed
		let bottomClearance: CGFloat = usesRegularPadFormSheet
			? (eligible ? 108 : 28)
			: (eligible ? 96 : 24)
		let list = VideoDetailCommentList(
			model: model,
			requestedID: requestedVideoID,
			highlightedRpid: highlightedCommentRpid,
			scrollToRpid: commentTargetRpid,
			showsHeader: false,
			showsInitialVideoSkeletons: true,
			closedTopPadding: 40,
			bottomClearance: bottomClearance,
			showsScrollIndicators: true,
			actions: rowActions,
			onRetryUnavailable: request.onRetryUnavailable,
			onRefresh: {
				guard isRouteActive(),
					  let activeSource = model.ensureCommentSource(for: requestedVideoID),
					  let request = model.prepareCommentRefresh(from: activeSource) else { return false }
				await model.performCommentRequest(request)
				return false
			},
			onScrollOffsetChange: nil
		)
		let validator = list.linkValidator()
		let lifetime = commentLinkLifetime.capture()
		var root = CommentReplyRoot(
			config: list.configuration(cinematic: cinematic), header: portraitCommentSheetHeader(model: model),
			composer: {
				portraitComposerBar(model: model).configuration(reduceTransparency: reduceTransparency,
																  animated: !reducesGeometry)
			},
			toast: model.toast.flatMap { $0.style == .error ? nil : $0 },
			linksCurrent: { lifetime.isCurrent() && isContainerPresented && showThread == nil && validator() }
		)
		root.openLink = openSheetURL
		return root
	}

	func portraitComposerBar(model: VideoDetailViewModel) -> VideoDetailCommentComposerBar {
		let submissionNavigation = CommentSubmissionNavigation(lifetime: commentLinkLifetime, coordinator: coordinator)
		let navigationIsCurrent: @MainActor () -> Bool = {
			submissionNavigation.isCurrent(in: coordinator) && isRouteActive()
				&& isContainerPresented && commentPresentation.isPresented
				&& showThread == nil && !replyPresentation.isPresented
		}
		return VideoDetailCommentComposerBar(
			composer: composer, model: model, requestedVideoID: requestedVideoID, bezelAware: false,
			isEditorVisible: { isContainerPresented && commentPresentation.isPresented && showThread == nil && isComposerEligible },
			isModelCurrent: { navigationIsCurrent() && model.hasCommentSource(for: requestedVideoID) },
			onRevealPostedComment: { postedRpid, target, postedModel, sourceIsCurrent in
				guard sourceIsCurrent(), let source = postedModel.currentCommentSource else { return }
				request.onCommentPosted()
				request.onCommentCountChanged()
				guard navigationIsCurrent() else { return }
				if let target {
					let root = postedModel.comments.first(where: { $0.rpid == target.rpid }) ?? target
					openCommentThread(CommentThreadTarget(
						oid: source.aid, type: 1, root: root, highlightRpid: postedRpid
					))
				} else if postedModel.comments.contains(where: { $0.rpid == postedRpid }) {
					commentTargetRpid = postedRpid
				}
			}
		)
	}

	private var rowActions: VideoDetailCommentRowActions {
		VideoDetailCommentRowActions(
			isRouteActive: isRouteActive,
			currentVideoID: { requestedVideoID },
			reply: { target in
				composer.beginReply(
					to: target,
					aid: model.videoInfo?.aid ?? 0
				)
			},
			openThread: { target in
				openCommentThread(target)
			},
			previewImages: { item in
				guard isContainerPresented, isRouteActive(), let host = state.host else { return }
				state.preview.show(item, from: host)
			},
			onAvatarTap: { mid in
				navigateFromSheet(to: .userSpace(mid))
			},
			onCommentCountChanged: {
				request.onCommentCountChanged()
			}
		)
	}

	func openCommentThread(_ target: CommentThreadTarget) {
		guard isRouteActive(), let source = model.currentCommentSource,
			  source.aid == target.oid, target.type == 1 else { return }
		replyPresentation.cancelPendingAction()
		commentLinkLifetime.invalidate()
		coordinator.contentLinks.cancel(lifetimeID: state.rootLinks.id)
		composer.collapse()
		replyPresentation.anchors.sourceProvider = { nil }
		composer.replyCommentSource = source
		showThread = target
		replyPresentation.isPresented = true
	}

	func closeCommentThread() {
		replyPresentation.cancelPendingAction()
		let threadID = showThread?.id
		replyPresentation.dismissThenPerform { finishCommentThreadDismissal(threadID) }
	}

	func finishCommentThreadDismissal(_ threadID: CommentThreadTarget.Identity?) {
		guard !replyPresentation.isPresented, showThread?.id == threadID else { return }
		if threadID != nil { commentLinkLifetime.invalidate() }
		showThread = nil
		composer.replyCommentSource = nil
		replyPresentation.anchors.sourceProvider = nil
	}

	func openSheetURL(
		_ url: URL,
		context: ContentLinkContext
	) {
		if EmoteText.seekSeconds(from: url) != nil {
			EmoteText.handleSeekURL(url)
			revealVideoAfterTimestampSeek()
			return
		}
		guard let origin = coordinator.contentLinkOrigin(context) else { return }
		coordinator.contentLinks.open(url, context: origin) { route in
			origin.beforeNavigate()
			navigateFromSheet(to: route)
		}
	}

	func dismissCommentSheet() {
		commentLinkLifetime.invalidate()
		portraitDrawer.dismiss()
	}

	func navigateFromSheet(to route: Route) {
		guard isRouteActive(), isContainerPresented else { return }
		composer.collapse()
		state.host?.viewIfLoaded?.endEditing(true)
		state.queue(route, for: contentKey)
		dismissCommentSheet()
	}
}

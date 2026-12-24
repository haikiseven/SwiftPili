import Observation
import UIKit

struct ArticleReaderSplitLayout {
	let primary: CGRect
	let panel: CGRect

	init(bounds: CGRect, hasComments: Bool, rightToLeft: Bool,
		 panes: DetailSplitPolicy.Panes? = nil, topInset: CGFloat = 0) {
		if let panes {
			primary = panes.primary
			panel = hasComments ? panes.companion.insetBy(dx: AppSpacing.l, dy: AppSpacing.l) : .zero
			return
		}
		guard hasComments else {
			primary = bounds
			panel = .zero
			return
		}
		let margin = DetailStageLayout.outerMargin
		let preferred = (bounds.width * DetailSplitPolicy.companionPreferredFraction).rounded()
		let width = min(max(0, bounds.width - margin), min(400, max(360, preferred)))
		let reserved = width + margin
		primary = CGRect(x: bounds.minX + (rightToLeft ? reserved : 0), y: bounds.minY,
						 width: max(0, bounds.width - reserved), height: bounds.height)
		// The article scrolls under the navigation bar. The fixed comment header must clear it.
		let top = bounds.minY + topInset + AppSpacing.l
		panel = CGRect(x: rightToLeft ? bounds.minX + margin : bounds.maxX - reserved,
					   y: top, width: width, height: max(0, bounds.maxY - margin - top))
	}
}

@MainActor
struct ArticleReaderContent {
	let article: [UIKitCommentFeedItem]
	let inlineHeading: UIKitCommentFeedItem?
	let comments: UIKitCommentFeedConfiguration
	let composer: CommentFeedPageController.Composer?
	let total: Int
	let sort: CommentSort?
	let onSort: (CommentSort) -> Void

	func feed(split: Bool) -> UIKitCommentFeedConfiguration {
		let expanded = composer?.expanded == true
		let layout = split ? ArticleFeedLayout.companion(composerVisible: composer != nil, composerExpanded: expanded)
						   : ArticleFeedLayout.singleColumn(composerVisible: composer != nil, composerExpanded: expanded)
		var feed = comments
		feed.headerSpacing = layout.headerSpacing
		feed.horizontalInset = layout.horizontalInset
		feed.topInset = layout.topInset
		feed.maxContentWidth = layout.maxContentWidth
		feed.bottomClearance = layout.bottomClearance
		feed.ignoresBottomSafeArea = layout.ignoresBottomSafeArea
		if !split {
			feed.headerItems = article
			if let inlineHeading { feed.headerItems.append(inlineHeading) }
		}
		return feed
	}
}

@MainActor
final class ArticleReaderPageController: UIViewController, UIKitCollectionControllable {
	// The reader manages safe areas and keyboard layout in its child feeds.
	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {}

	private let supportsPadSplit: Bool
	var readerID: Int?
	var readerModel = ArticleReaderViewModel()
	var readerRelationship = DetailAuthorRelationship()
	var readerPresentation = ArticleCommentPresentation(account: nil)
	let readerBinder = ObservationBinder<Void>()
	var readerGeneration: UInt64 = 0
	var readerAccount: BlocklistManager.AccountSource?
	var readerScope: DetailAuthorRelationship.Scope?
	var readerTask: Task<Void, Never>?
	var authorTask: Task<Void, Never>?
	let primaryPage = CommentFeedPageController()
	var primary: UIKitCommentFeedViewController { primaryPage.feed }
	let commentPage = CommentFeedPageController()
	var comments: UIKitCommentFeedViewController { commentPage.feed }
	let panel = UIView()
	let heading = CommentSectionHeading.makeView(total: 0)
	let sortControl = CommentSortControl()
	private let header = UIStackView()
	private let divider = UIView()
	private var rightToLeft = false
	private var content: ArticleReaderContent?
	private var environment = CommentFeedEnvironment()
	private var split: Bool?
	private var pendingReadingAnchor: DetailReadingAnchor?
	private(set) var web: ArticleWebController?
	private let trailing = PageTrailingButton()
	private var preferences: ArticleReaderPreferences?
	private weak var typography: ArticleTypographyController?
	private lazy var typographyItem: UIBarButtonItem = {
		let item = UIBarButtonItem(image: UIImage(systemName: "textformat.size"), primaryAction: UIAction { [weak self] _ in
			self?.showTypography()
		})
		item.accessibilityLabel = String(localized: "Reader Typography")
		item.tintColor = .label
		return item
	}()
	private let previewOwner = UUID()
	private weak var preview: ImagePreviewOverlayCoordinator?
	private let threadSheet = PageNavigationSheet()
	private var thread: ArticleThreadPresentation?
	var parentLink: ContentLinkContext?
	private let readerLinks = ContentLinkLifetime()
	var defersLinks = false

	func readerLinkContext(parent: ContentLinkContext?) -> ContentLinkContext {
		let child = readerLinks.capture().guarded { [weak self, weak presentation = readerPresentation] in
			guard let self, let presentation, presentation.page === self,
				  presentation.isCurrentAccount else { return false }
			return self.navigationController?.topViewController === self
		}
		return parent?.joining(child, presentsFeedback: false) ?? child
	}

	init(supportsPadSplit: Bool = true) {
		self.supportsPadSplit = supportsPadSplit
		super.init(nibName: nil, bundle: nil)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func openURL(_ url: URL) { environment.openURL?(url) }

	func prepareReader(cvid: Int, account: BlocklistManager.AccountSource?) {
		guard readerID != cvid || readerAccount != account else { return }
		pendingReadingAnchor = nil
		split = nil
		readerLinks.invalidate()
		readerTask?.cancel()
		readerTask = nil
		authorTask?.cancel()
		authorTask = nil
		readerPresentation.page = nil
		if readerID != nil {
			dismissThread()
			dismissPreview()
			readerModel.commentComposer.resetSource()
		}
		readerModel = ArticleReaderViewModel()
		readerRelationship = DetailAuthorRelationship()
		readerPresentation = ArticleCommentPresentation(account: account)
		readerID = cvid
		readerAccount = account
		readerPresentation.page = self
	}

	func dismissThread() { threadSheet.dismiss(animated: false) }

	func presentThread(_ target: CommentThreadTarget, upMid: Int?, animated: Bool,
					   isCurrent: @escaping @MainActor @Sendable () -> Bool,
					   onDismiss: @escaping () -> Void) -> Bool {
		guard thread == nil, web == nil, isCurrent(), let app = environment.coordinator else { return false }
		let presentation = ArticleThreadPresentation(
			target: target,
			retainedStore: readerModel.threadStore(for: target),
			upMid: upMid,
			animated: animated,
			app: app,
			isCurrent: isCurrent,
			sheet: threadSheet
		)
		presentation.update(environment, parent: parentLink, defersLinks: defersLinks)
		guard threadSheet.present(presentation.page, from: self, form: false, detents: [.large()], cleanup: {
			[weak self, presentation] in
			presentation.tearDown()
			self?.thread = nil
			onDismiss()
		}) else {
			presentation.tearDown()
			return false
		}
		thread = presentation
		presentation.observeFeedback()
		return true
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		view.trackDivisionLayout()
		view.backgroundColor = .systemBackground
		embed(primaryPage, in: view)
		panel.backgroundColor = .secondarySystemGroupedBackground
		panel.layer.cornerRadius = AppRadius.panel
		panel.layer.cornerCurve = .continuous
		panel.layer.borderWidth = 0.5
		panel.clipsToBounds = true
		panel.isHidden = true
		view.addSubview(panel)

		header.alignment = .center
		header.spacing = AppSpacing.s
		header.addArrangedSubview(heading)
		header.addArrangedSubview(UIView())
		header.addArrangedSubview(sortControl)
		sortControl.setContentCompressionResistancePriority(.required, for: .horizontal)
		panel.addSubview(header)
		divider.backgroundColor = AppDivider.standard.color
		panel.addSubview(divider)
		embed(commentPage, in: panel)
		comments.collectionView.scrollsToTop = false
		registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self,
								 UITraitHorizontalSizeClass.self]) {
			(self: ArticleReaderPageController, _) in self.view.setNeedsLayout()
		}
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		installTypography()
		if readerBinder.isSuspended { readerBinder.resume(forceApply: true) }
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		installTypography()
		if readerBinder.isSuspended { readerBinder.resume(forceApply: true) }
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		readerBinder.suspend()
	}

	private func installTypography() {
		trailing.update(preferences == nil ? nil : typographyItem, from: self)
		if let preferences {
			typography?.controls.render(preferences.snapshot, accent: .biliAccent)
		} else {
			typography?.dismiss(animated: false)
		}
	}

	private func showTypography() {
		guard let preferences, view.window != nil, presentedViewController == nil else { return }
		let popover = ArticleTypographyController(preferences: preferences, anchor: typographyItem)
		typography = popover
		present(popover, animated: true)
	}

	func showPreview(_ item: ImagePreviewItem) {
		guard web == nil, let window = viewIfLoaded?.window, let scene = window.windowScene else { return }
		let overlay = ImagePreviewOverlayCoordinator.shared(for: scene)
		if preview !== overlay { dismissPreview() }
		preview = overlay
		overlay.present(item: item, ownerID: previewOwner, sourceWindow: window, clearBinding: { _ in })
	}

	func dismissPreview() {
		preview?.dismiss(ownerID: previewOwner, animated: false)
		preview = nil
	}

	func showWeb(_ url: URL, environment: CommentFeedEnvironment) {
		loadViewIfNeeded()
		self.environment = environment
		overrideUserInterfaceStyle = environment.snapshot.colorScheme
		preferences = nil
		installTypography()
		if web?.matches(url) != true {
			removeWeb()
			dismissPreview()
			threadSheet.dismiss(animated: false)
			content = nil
			pendingReadingAnchor = nil
			split = nil
			primaryPage.tearDown()
			commentPage.tearDown()
			primaryPage.view.isHidden = true
			panel.isHidden = true
			let controller = ArticleWebController(url: url)
			web = controller
			embed(controller, in: view)
		}
		web?.onOpenNativeLink = environment.openURL
		view.setNeedsLayout()
	}

	private func removeWeb() {
		guard let web else { return }
		web.willMove(toParent: nil)
		web.tearDown()
		web.view.removeFromSuperview()
		web.removeFromParent()
		self.web = nil
		primaryPage.view.isHidden = false
	}

	func showReader(_ content: ArticleReaderContent, environment: CommentFeedEnvironment,
					preferences: ArticleReaderPreferences?) {
		loadViewIfNeeded()
		removeWeb()
		self.content = content
		self.environment = environment
		self.preferences = preferences
		thread?.update(environment, parent: parentLink, defersLinks: defersLinks)
		installTypography()
		updateColumns(refresh: true)
		view.setNeedsLayout()
	}

	private var displayPanes: DetailSplitPolicy.Panes? {
		DetailSplitPolicy.panes(in: view.safeAreaLayoutGuide.layoutFrame, division: view.activeVerticalDivision,
								rtl: environment.snapshot.layoutDirection == .rightToLeft)
	}

	private func updateColumns(refresh: Bool = false) {
		guard let content else { return }
		let sizeClass = view.window == nil ? environment.snapshot.horizontalSizeClass : traitCollection.horizontalSizeClass
		let verticalClass = view.window == nil ? .regular : traitCollection.verticalSizeClass
		let usesSplit = supportsPadSplit && (displayPanes != nil || DetailSplitPolicy.usesSplit(
			isRegularWidth: sizeClass == .regular && verticalClass != .compact,
			supportsPadSplit: supportsPadSplit,
			containerSize: view.safeAreaLayoutGuide.layoutFrame.size
		))
		guard refresh || split != usesSplit else { return }
		if let split, split != usesSplit {
			pendingReadingAnchor = split ? comments.captureDetailAnchor() ?? primary.captureDetailAnchor()
										 : primary.captureDetailAnchor()
		}
		split = usesSplit
		if usesSplit {
			apply(article: content.article, comments: content.inlineHeading == nil ? nil : content.feed(split: true),
				  total: content.total, sort: content.sort, environment: environment,
				  composer: content.composer, onSort: content.onSort)
		} else {
			overrideUserInterfaceStyle = environment.snapshot.colorScheme
			if !panel.isHidden {
				panel.isHidden = true
				commentPage.apply(config: .init(), environment: environment, header: nil, locating: false, bottomInset: 0)
			}
			let feed = content.feed(split: false)
			let list = primary.collectionView
			// The shared feed resets to the top when skeletons become rows. Here the
			// reader may already be partway through the article above those rows.
			let restoreOffset = primary.config.skeletonCount > 0 && !feed.items.isEmpty
				&& primary.orderedHeaderIDs == feed.headerItems.map(\.id)
				&& !list.isTracking && !list.isDecelerating && list.contentOffset.y > 0
			let offset = list.contentOffset
			primaryPage.apply(config: feed, environment: environment, header: nil,
							  locating: false, bottomInset: 0, composer: content.composer)
			if restoreOffset && list.contentOffset.y < offset.y {
				let bottom = list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height
				list.setContentOffset(CGPoint(x: offset.x, y: min(offset.y, max(0, bottom))), animated: false)
			}
		}
	}

	private func embed(_ child: UIViewController, in container: UIView) {
		addChild(child)
		container.addSubview(child.view)
		child.didMove(toParent: self)
	}

	func apply(article: [UIKitCommentFeedItem], comments feed: UIKitCommentFeedConfiguration?,
			   total: Int, sort: CommentSort?, environment: CommentFeedEnvironment,
			   composer: CommentFeedPageController.Composer? = nil,
			   onSort: @escaping (CommentSort) -> Void) {
		loadViewIfNeeded()
		rightToLeft = environment.snapshot.layoutDirection == .rightToLeft
		overrideUserInterfaceStyle = environment.snapshot.colorScheme == .dark ? .dark : .light
		let margin = DetailStageLayout.outerMargin
		let body = UIKitCommentFeedConfiguration(
			headerItems: article, headerSpacing: AppSpacing.l, horizontalInset: ArticleFeedLayout.readingInset,
			topInset: AppSpacing.l, maxContentWidth: ArticleFeedLayout.readingWidth, bottomClearance: margin + AppSpacing.s,
			keyboardDismissMode: .interactive
		)
		primaryPage.apply(config: body, environment: environment, header: nil, locating: false, bottomInset: 0)
		panel.isHidden = feed == nil
		CommentSectionHeading.update(heading, total: total)
		sortControl.isHidden = sort == nil
		sortControl.update(sort ?? .latest, cinematic: environment.snapshot.appSurface == .cinematic, onSelect: onSort)
		commentPage.apply(config: feed ?? .init(), environment: environment, header: nil, locating: false,
						  bottomInset: 0, composer: feed == nil ? nil : composer)
		view.setNeedsLayout()
	}

	override func viewWillLayoutSubviews() {
		super.viewWillLayoutSubviews()
		if let web {
			web.view.frame = view.bounds
			return
		}
		updateColumns()
		var bounds = view.bounds
		let safe = view.safeAreaLayoutGuide.layoutFrame
		bounds.origin.x = safe.minX
		bounds.size.width = safe.width
		if !panel.isHidden { bounds.size.height = max(0, safe.maxY - bounds.minY) }
		let layout = ArticleReaderSplitLayout(bounds: bounds, hasComments: !panel.isHidden,
											  rightToLeft: rightToLeft, panes: split == true ? displayPanes : nil,
											  topInset: view.safeAreaInsets.top)
		primaryPage.view.frame = layout.primary
		guard !panel.isHidden else { return }
		panel.frame = layout.panel
		panel.layer.borderColor = UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.06).cgColor
		let inset = comments.config.horizontalInset
		let width = max(0, panel.bounds.width - 2 * inset)
		let height = header.systemLayoutSizeFitting(
			CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
			withHorizontalFittingPriority: .required,
			verticalFittingPriority: .fittingSizeLevel
		).height
		header.frame = CGRect(x: inset, y: AppSpacing.l, width: width, height: ceil(height))
		divider.frame = CGRect(x: 0, y: header.frame.maxY + AppSpacing.m, width: panel.bounds.width,
							   height: AppDivider.thickness(traitCollection))
		let top = divider.frame.maxY
		commentPage.view.frame = CGRect(x: 0, y: top, width: panel.bounds.width, height: max(0, panel.bounds.height - top))
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		guard let anchor = pendingReadingAnchor else { return }
		pendingReadingAnchor = nil
		if split == true, case .item = anchor.key {
			commentPage.view.layoutIfNeeded()
			comments.restoreDetailAnchor(anchor)
		} else {
			primaryPage.view.layoutIfNeeded()
			primary.restoreDetailAnchor(anchor)
		}
	}

	func tearDown() {
		readerGeneration &+= 1
		readerBinder.stop()
		readerLinks.invalidate()
		parentLink = nil
		environment = CommentFeedEnvironment()
		readerPresentation.page = nil
		readerTask?.cancel()
		authorTask?.cancel()
		readerTask = nil
		authorTask = nil
		readerID = nil
		readerAccount = nil
		readerScope = nil
		content = nil
		preferences = nil
		trailing.update(nil, from: self)
		typography?.dismiss(animated: false)
		threadSheet.dismiss(animated: false)
		dismissPreview()
		removeWeb()
		primaryPage.tearDown()
		commentPage.tearDown()
	}
}

@MainActor
private final class ArticleThreadPresentation {
	let page = CommentThreadPageController()
	private let links = ContentLinkLifetime()
	private weak var sheet: PageNavigationSheet?
	private let app: AppCoordinator
	private let content: CommentThreadContent
	private let closeItem: UIBarButtonItem
	private let feedbackBinder = ObservationBinder<Void>()
	private weak var alert: UIAlertController?
	private let notice = NativeToastView(effect: nil)
	private let undo = UIButton(type: .system)

	init(target: CommentThreadTarget, retainedStore: CommentThreadStore, upMid: Int?, animated: Bool,
		 app: AppCoordinator, isCurrent: @escaping @MainActor @Sendable () -> Bool, sheet: PageNavigationSheet) {
		self.app = app
		self.sheet = sheet
		closeItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak sheet] _ in
			sheet?.dismiss()
		})
		content = CommentThreadContent(
			thread: retainedStore, threadContext: .init(oid: target.oid, root: target.root, type: target.type),
			highlightRpid: target.highlightRpid, upMid: upMid, isStandalonePage: false,
			onAvatarTap: { [weak sheet, weak app] mid in
				guard isCurrent() else { return }
				sheet?.dismissThen { app?.navigate(to: .userSpace(mid)) }
			}, isNavigationCurrent: isCurrent, animated: animated
		)
		page.title = String(localized: "Thread")
		page.navigationItem.largeTitleDisplayMode = .never
		page.edgesForExtendedLayout = .bottom
		page.view.backgroundColor = .systemGroupedBackground
		page.navigationItem.leftBarButtonItem = closeItem
		let feedback = UIStackView(arrangedSubviews: [notice, undo])
		feedback.axis = .vertical
		feedback.alignment = .center
		feedback.spacing = AppSpacing.s
		feedback.translatesAutoresizingMaskIntoConstraints = false
		page.view.addSubview(feedback)
		NSLayoutConstraint.activate([
			feedback.centerXAnchor.constraint(equalTo: page.view.centerXAnchor),
			feedback.widthAnchor.constraint(lessThanOrEqualTo: page.view.widthAnchor, constant: -32),
			feedback.bottomAnchor.constraint(equalTo: page.view.keyboardLayoutGuide.topAnchor, constant: -92)
		])
		undo.addAction(UIAction { _ in ContentFilterUndoToastCenter.shared.performUndo() }, for: .touchUpInside)
	}

	func update(_ environment: CommentFeedEnvironment, parent: ContentLinkContext?, defersLinks: Bool) {
		let child = links.capture().guarded { [weak self] in
			self?.content.navigationAllowsInteraction == true
		}.preparingNavigation { [weak sheet] in
			sheet?.dismiss()
		}
		let origin = parent?.joining(child, presentsFeedback: true) ?? child
		var scoped = environment
		scoped.openURL = { [weak app, upstream = environment.openURL] url in
			guard origin.isCurrent(), let app else { return }
			if !defersLinks && BiliURLParser.handlesContent(url) {
				app.openContentURL(url, context: origin)
			} else {
				upstream?(url)
			}
		}
		page.update(content, environment: scoped)
	}

	func observeFeedback() {
		feedbackBinder.start(derive: { [app] in
			let notices = AppNoticeCenter.shared
			_ = app.contentLinks.presentation
			_ = notices.message
			_ = notices.alert
			_ = ContentFilterUndoToastCenter.shared.currentToast
		}, apply: { [weak self] _, _ in
			self?.applyFeedback()
		})
	}

	private func applyFeedback() {
		let notices = AppNoticeCenter.shared
		let link = app.contentLinks.presentation
		let message = notices.message
		let error = notices.alert
		let toast = ContentFilterUndoToastCenter.shared.currentToast
		notice.isHidden = message == nil
		notice.configure(message)
		undo.isHidden = toast == nil
		if let toast {
			var config = UIButton.Configuration.filled()
			config.image = UIImage(systemName: toast.systemImage)
			config.imagePadding = 8
			config.title = "\(toast.message)  \(toast.undoLabel)"
			config.cornerStyle = .capsule
			undo.configuration = config
		}
		page.navigationItem.leftBarButtonItem = closeItem
		guard let link, link.scopeID == links.id else {
			alert?.dismiss(animated: false)
			if let error, page.presentedViewController == nil, page.view.window != nil {
				let prompt = UIAlertController(title: String(localized: "Operation Failed"), message: error.text,
											   preferredStyle: .alert)
				prompt.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { _ in
					notices.dismissAlert(id: error.id)
				})
				page.present(prompt, animated: true)
			}
			return
		}
		let controller = app.contentLinks
		let cancel = { controller.cancel(requestID: link.id) }
		let prompt: UIAlertController
		switch link.status {
		case .loading:
			let item = UIBarButtonItem(title: String(localized: "Opening Link"), image: UIImage(systemName: "xmark.circle"),
									   primaryAction: UIAction { _ in cancel() })
			item.accessibilityLabel = String(localized: "Cancel")
			page.navigationItem.leftBarButtonItem = item
			return
		case .failed(let reason):
			prompt = UIAlertController(title: String(localized: "Unable to Open Link"), message: reason, preferredStyle: .alert)
			prompt.addAction(UIAlertAction(title: String(localized: "Retry"), style: .default) { _ in controller.retry(link.id) })
		case .unsupported:
			prompt = UIAlertController(title: String(localized: "Link Unavailable"),
									   message: String(localized: "This link cannot be opened in SwiftPili."), preferredStyle: .alert)
		}
		guard page.presentedViewController == nil else { return }
		if BiliLinkHostPolicy.isSupportedScheme(link.pageURL.scheme) {
			prompt.addAction(UIAlertAction(title: String(localized: "Open Original Page"), style: .default) { _ in
				controller.openPage(link.id)
			})
		}
		prompt.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in cancel() })
		alert = prompt
		page.present(prompt, animated: true)
	}

	func tearDown() {
		feedbackBinder.stop()
		links.deactivate()
		app.contentLinks.cancel(lifetimeID: links.id)
		page.tearDown()
	}
}

import Observation
import SwiftUI
import UIKit

@MainActor
enum ArticleRoutePage {
	static func make(_ input: NativeRouteInput, cvid: Int) -> NativeRoutePage {
		NativeRoutePage(ArticleReaderPageController()) { page, input in
			guard case .article(let cvid, let state) = input.destination else { return }
			let values = input.environment
			page.defersLinks = values.contentLinkDefersToParent
			page.bindReader(cvid: cvid, coordinator: input.coordinator, animated: !input.motion.reducesGeometry,
							values: values, state: state, nativeStack: input.nativeDismiss != nil)
		}
	}
}

@MainActor
@Observable
final class ArticleRouteState {
	private(set) var title: String?
	@ObservationIgnored private weak var presentation: ArticleCommentPresentation?
	@ObservationIgnored private var cvid: Int?

	init() {}

	var navigationTitle: String { title ?? String(localized: "Article") }

	func handoff(cvid: Int) -> HandoffTarget? {
		guard cvid > 0 else { return nil }
		return .article(cvid: cvid, title: title ?? "")
	}

	func isCurrent() -> Bool {
		guard let cvid, let presentation else { return false }
		return presentation.page?.readerID == cvid && presentation.isCurrentAccount
	}

	func update(cvid: Int, title: String?, presentation: ArticleCommentPresentation) {
		self.cvid = cvid
		self.presentation = presentation
		if self.title != title { self.title = title }
	}
}

private extension ArticleReaderPageController {
	@MainActor
	struct ArticleSourceCapture {
		let model: ArticleReaderViewModel
		let requestedCvid: Int
		let source: ArticleReaderViewModel.SourceReceipt?
		let relationship: DetailAuthorRelationship
		let presentation: ArticleCommentPresentation
		let coordinator: AppCoordinator
		let accessibilitySize: Bool
		let reduceTransparency: Bool
		let animated: Bool

		var isCurrent: Bool {
			presentation.isCurrentAccount && presentation.page?.readerID == requestedCvid
		}

		var authorScope: DetailAuthorRelationship.Scope? {
			.init(content: .article(requestedCvid), mid: model.header.author?.mid)
		}

		var articleURL: URL {
			URL(string: "https://www.bilibili.com/read/cv\(requestedCvid)")!
		}
	}

	func bindReader(cvid: Int, coordinator: AppCoordinator, animated: Bool,
					values: AppServiceEnvironment, state: ArticleRouteState, nativeStack: Bool) {
		readerGeneration &+= 1
		let generation = readerGeneration
		prepareReader(cvid: cvid, account: BlocklistManager.AccountSource.capture())
		var pending: (
			account: BlocklistManager.AccountSource?,
			capture: ArticleSourceCapture,
			content: ArticleReaderContent?,
			scope: DetailAuthorRelationship.Scope?,
			environment: CommentFeedEnvironment,
			title: String?
		)?
		readerBinder.start(initiallySuspended: readerBinder.isSuspended, derive: { [weak self, weak coordinator] in
			guard let self, let coordinator else {
				pending = nil
				return
			}
			let account = BlocklistManager.AccountSource.capture()
			let context = CommentFeedContext()
			let capture = ArticleSourceCapture(
				model: self.readerModel, requestedCvid: cvid, source: self.readerModel.source(for: cvid),
				relationship: self.readerRelationship, presentation: self.readerPresentation,
				coordinator: coordinator, accessibilitySize: values.dynamicTypeSize.isAccessibilitySize,
				reduceTransparency: values.effectiveReduceTransparency, animated: animated
			)
			pending = (
				account,
				capture,
				Self.readerContent(capture, context: context),
				capture.authorScope,
				context.environment(values, coordinator: coordinator),
				self.readerModel.header.title
			)
		}, apply: { [weak self, weak coordinator] _, _ in
			guard let self, let coordinator, let result = pending else { return }
			pending = nil
			if self.readerID != cvid || self.readerAccount != result.account {
				self.prepareReader(cvid: cvid, account: result.account)
				self.readerBinder.invalidate(forceApply: true)
				return
			}
			self.parentLink = values.contentLinkContext
			var scoped = result.environment
			if nativeStack {
				self.parentLink = self.readerLinkContext(parent: self.parentLink)
				scoped.openURL = { [weak coordinator, origin = self.parentLink, upstream = result.environment.openURL,
									deferred = self.defersLinks] url in
					guard let origin, origin.isCurrent(), let coordinator else { return }
					if !deferred && BiliURLParser.handlesContent(url) {
						coordinator.openContentURL(url, context: origin)
					} else {
						upstream?(url)
					}
				}
			}
			self.updateReader(result.capture, content: result.content, scope: result.scope, environment: scoped)
			let presentation = result.capture.presentation
			let title = result.title
			// Publish only navigation metadata, outside the representable update.
			Task { @MainActor [weak self, weak presentation] in
				guard self?.readerGeneration == generation, let presentation,
					  presentation.isCurrentAccount else { return }
				state.update(cvid: cvid, title: title, presentation: presentation)
			}
		})
	}

	func updateReader(_ capture: ArticleSourceCapture, content: ArticleReaderContent?,
					  scope: DetailAuthorRelationship.Scope?,
					  environment: CommentFeedEnvironment) {
		guard capture.isCurrent else { return }
		if readerTask == nil {
			readerTask = Task { [model = capture.model, id = capture.requestedCvid] in
				guard !Task.isCancelled else { return }
				await model.load(cvid: id)
			}
		}
		if authorTask == nil || readerScope != scope {
			readerScope = scope
			authorTask?.cancel()
			authorTask = Task {
				guard !Task.isCancelled else { return }
				await Self.refreshAuthorRelationship(scope, capture: capture)
			}
		}
		if let content {
			showReader(content, environment: environment,
					   preferences: capture.model.parseFailed ? nil : ArticleReaderPreferences.shared)
		} else {
			showWeb(capture.articleURL, environment: environment)
		}
	}

	// MARK: - Native reader

	private static func refreshAuthorRelationship(_ scope: DetailAuthorRelationship.Scope?, capture: ArticleSourceCapture) async {
		await capture.relationship.load(scope, isCurrent: { capture.isCurrent && capture.authorScope == scope })
	}

	private static func articleHeader(_ capture: ArticleSourceCapture) -> ArticleReaderHeader {
		let scope = capture.authorScope
		let content = capture.model.header
		return ArticleReaderHeader(
			content: content,
			relationship: capture.relationship.presentation(for: scope),
			onAuthor: {
				if let author = content.author { capture.coordinator.navigate(to: .userSpace(author.mid)) }
			},
			onFollow: { capture.relationship.toggle(scope, isCurrent: { capture.isCurrent && capture.authorScope == scope }) },
			onRetry: { Task { await refreshAuthorRelationship(scope, capture: capture) } },
			onBanner: {
				guard sourceIsCurrent(capture), let banner = content.banner else { return }
				capture.presentation.page?.showPreview(ImagePreviewItem(urls: [banner.url], index: 0))
			}
		)
	}

	private static func articleHeaderItems(capture: ArticleSourceCapture) -> [UIKitCommentFeedItem] {
		let model = capture.model
		var headerItems: [UIKitCommentFeedItem] = []
		let header = articleHeader(capture)
		let accessibilitySize = capture.accessibilitySize
		let accent = AccentStore.shared.semanticAccent
		let headerFP = ArticleHeaderFingerprint(
			content: header.content, relationship: header.relationship, scope: capture.authorScope, accent: accent,
			source: capture.source, accessibilitySize: accessibilitySize
		)
		headerItems.append(UIKitCommentFeedItem(
			id: "article-header", fingerprint: headerFP,
			nativeView: { header.makeNativeView(accessibilitySize: accessibilitySize) }
		))
		let typography = ArticleReaderPreferences.shared.snapshot
		for item in model.indexedBlocks {
			let openURL: @MainActor (URL) -> Void = { url in
				guard sourceIsCurrent(capture) else { return }
				capture.presentation.page?.openURL(url)
			}
			let openImage: @MainActor () -> Void = {
				guard sourceIsCurrent(capture), let index = item.imageIndex,
					  model.imageURLs.indices.contains(index) else { return }
				capture.presentation.page?.showPreview(ImagePreviewItem(urls: model.imageURLs, index: index))
			}
			let imagePrefetch: (@MainActor (CGFloat, CGFloat) -> [UIKitCoverPipeline.CoverRequest])?
			if case .image(let picture) = item.block {
				imagePrefetch = { width, scale in
					NativeArticleImage.prefetchRequest(for: picture, width: width, scale: scale).map { [$0] } ?? []
				}
			} else {
				imagePrefetch = nil
			}
			headerItems.append(UIKitCommentFeedItem(
				id: "article-block-\(item.id)",
				fingerprint: ArticleBlockFingerprint(
					block: item.block, imageIndex: item.imageIndex, typography: typography,
					source: capture.source, accent: accent
				),
				estimatedHeight: { [block = item.block] width in
					ArticleBlockView.estimatedHeight(block, typography: typography, width: width)
				},
				prefetchRequests: imagePrefetch,
				updateNativeView: { existing in
					ArticleBlockView.updateNativeView(
						existing, block: item.block, typography: typography,
						openURL: openURL, openImage: openImage
					)
				},
				nativeView: {
					ArticleBlockView.makeNativeView(
						block: item.block, typography: typography,
						openURL: openURL, openImage: openImage
					)
				}
			))
		}
		if model.isLoading, model.blocks.isEmpty {
			headerItems.append(UIKitCommentFeedItem(id: "article-loading", fingerprint: 0, nativeView: {
				let spinner = UIActivityIndicatorView(style: .medium)
				spinner.startAnimating()
				let stack = UIStackView(arrangedSubviews: [spinner])
				stack.axis = .vertical
				stack.alignment = .center
				stack.isLayoutMarginsRelativeArrangement = true
				stack.directionalLayoutMargins = .init(top: 60, leading: 0, bottom: 60, trailing: 0)
				return stack
			}))
		}
		if !model.blocks.isEmpty {
			let actions = NativeArticleActions(model: model, source: capture.source, url: capture.articleURL)
			headerItems.append(UIKitCommentFeedItem(
				id: "article-actions", fingerprint: actions,
				updateNativeView: { actions.update($0, model: model) }, nativeView: { actions.makeView(model: model) }
			))
		}
		return headerItems
	}

	private static func inlineHeading(total: Int) -> UIKitCommentFeedItem {
		UIKitCommentFeedItem(id: "article-comments-header", fingerprint: total, nativeView: {
			let separator = UIView()
			separator.backgroundColor = AppDivider.standard.color
			AppDivider.constraint(for: separator).isActive = true
			let heading = CommentSectionHeading.makeView(total: total)
			heading.addArrangedSubview(UIView())
			let stack = UIStackView(arrangedSubviews: [separator, heading])
			stack.axis = .vertical
			stack.spacing = 14
			return stack
		})
	}

	private static func articleFooterState(
		model: ArticleReaderViewModel, source: ArticleReaderViewModel.SourceReceipt?, showsInitialSkeletons: Bool
	) -> ArticleFooterFingerprint? {
		guard !model.blocks.isEmpty else { return nil }
		if model.commentsClosed {
			return ArticleFooterFingerprint(
				source: source, receipt: model.commentListReceipt, commentsClosed: true,
				isLoading: false, isEmpty: false, hasLoaded: true, failure: nil
			)
		}
		guard !showsInitialSkeletons else { return nil }
		let needsFeedback = model.isLoadingComments || model.commentFeedback.failure != nil || model.comments.isEmpty
		guard needsFeedback else { return nil }
		return ArticleFooterFingerprint(
			source: source,
			receipt: model.commentListReceipt,
			commentsClosed: false,
			isLoading: model.isLoadingComments,
			isEmpty: model.comments.isEmpty,
			hasLoaded: model.commentFeedback.hasLoaded,
			failure: model.commentFeedback.failure
		)
	}

	private static func articleFooterView(
		for state: ArticleFooterFingerprint,
		capture: ArticleSourceCapture,
		receipt: ArticleReaderViewModel.CommentListReceipt?
	) -> UIView {
		if state.commentsClosed {
			CommentLoadFeedbackView.closed()
		} else {
			commentFeedback(for: capture, receipt: receipt).makeView()
		}
	}
}

private extension ArticleReaderPageController {
	private static func sourceIsCurrent(_ capture: ArticleSourceCapture) -> Bool {
		guard let source = capture.source else { return false }
		return capture.isCurrent
			&& capture.model.source(for: capture.requestedCvid) == source
	}

	private static func commentRow(_ comment: CommentResult.CommentItem, capture: ArticleSourceCapture) -> CommentRowView {
		let model = capture.model
		return CommentRowView(
			comment: comment,
			upMid: model.info?.mid,
			onReply: { target in
				guard sourceIsCurrent(capture), capture.presentation.isCurrentAccount, !capture.presentation.showingThread,
					  AuthManager.shared.isLoggedIn, !model.commentsClosed else { return }
				model.commentComposer.open(replyingTo: target)
			},
			onViewThread: { root in
				openCommentThread(root, capture: capture)
			},
			onOpenReply: { root, rpid in
				openCommentThread(root, highlightRpid: rpid, capture: capture)
			},
			onImageTap: { item in
				guard sourceIsCurrent(capture) else { return }
				capture.presentation.page?.showPreview(item)
			},
			onDelete: {
				guard sourceIsCurrent(capture) else { return }
				model.removeComment(rpid: comment.rpid)
			}
		)
	}

	private static func openCommentThread(
		_ root: CommentResult.CommentItem, highlightRpid: Int? = nil,
		capture: ArticleSourceCapture
	) {
		let presentation = capture.presentation
		guard sourceIsCurrent(capture), presentation.isCurrentAccount, !presentation.showingThread,
			  let page = presentation.page else { return }
		let target = CommentThreadTarget(
			oid: capture.requestedCvid, type: 12, root: root, highlightRpid: highlightRpid
		)
		capture.coordinator.contentLinks.cancel()
		capture.model.commentComposer.collapse()
		presentation.showingThread = page.presentThread(
			target, upMid: capture.model.info?.mid, animated: capture.animated,
			isCurrent: { sourceIsCurrent(capture) && presentation.isCurrentAccount },
			onDismiss: { presentation.showingThread = false }
		)
	}

	private static func commentFeedback(
		for capture: ArticleSourceCapture, receipt: ArticleReaderViewModel.CommentListReceipt?
	) -> CommentLoadFeedbackView {
		let model = capture.model
		let requestedCvid = capture.requestedCvid
		return CommentLoadFeedbackView(
			feedback: model.commentFeedback, isLoading: model.isLoadingComments,
			isEmpty: model.comments.isEmpty, retry: {
				guard capture.isCurrent,
					  let activeSource = model.source(for: requestedCvid) else { return }
				let liveReceipt = model.commentListReceipt
				let request = model.commentFeedback.failure == .pagination
					? model.prepareMoreComments(from: liveReceipt) : model.prepareCommentRefresh(from: activeSource)
				if let request { Task { await model.performCommentRequest(request) } }
			}
		)
	}
}

// Capture observable values while building the feed, not when a cell is dequeued.
struct NativeArticleActions: Hashable, Sendable {
	let source: ArticleReaderViewModel.SourceReceipt?
	let url: URL
	let liked, favorited, coined: Bool
	let likeCount, favoriteCount, coinCount, remainingCoins: Int
	let likeBusy, mutating: Bool
	let accent: Color

	@MainActor
	init(model: ArticleReaderViewModel, source: ArticleReaderViewModel.SourceReceipt?, url: URL) {
		self.source = source
		self.url = url
		liked = model.liked
		favorited = model.favorited
		coined = model.isCoined
		likeCount = model.likeCount
		favoriteCount = model.favoriteCount
		coinCount = model.coinStatCount
		remainingCoins = model.remainingCoins
		likeBusy = model.isPerforming(.like)
		mutating = model.isMutatingAction
		accent = AccentStore.shared.semanticAccent
	}

	@MainActor
	func makeView(model: ArticleReaderViewModel) -> UIView {
		let scroll = ActionBar()
		let stack = scroll.stack
		stack.spacing = AppSpacing.element
		scroll.showsHorizontalScrollIndicator = false
		scroll.scrollsToTop = false
		scroll.contentInsetAdjustmentBehavior = .never
		scroll.addSubview(stack)
		stack.translatesAutoresizingMaskIntoConstraints = false
		let content = scroll.contentLayoutGuide
		NSLayoutConstraint.activate([
			stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
			stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
			stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
			stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
			stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor, constant: -8)
		])

		configure(scroll, model: model)
		return scroll
	}

	@MainActor
	func update(_ view: UIView, model: ArticleReaderViewModel) -> Bool {
		guard let scroll = view as? ActionBar, scroll.state?.source == source, scroll.state?.url == url else {
			return false
		}
		configure(scroll, model: model)
		return true
	}

	private final class ActionBar: UIScrollView {
		let stack = UIStackView()
		var state: NativeArticleActions?
	}

	private final class ActionButton: ContentActionButton {
		var count: Int?
		var invoke: ((UIButton) -> Void)?
		override var intrinsicContentSize: CGSize {
			CGSize(width: super.intrinsicContentSize.width, height: ContentActionStyle.rowHeight)
		}
	}

	@MainActor
	private func configure(_ scroll: ActionBar, model: ArticleReaderViewModel) {
		let stack = scroll.stack
		var index = 0
		func addButton(
			_ kind: ContentActionKind, active: Bool = false, count: Int? = nil, busy: Bool = false,
			action: @escaping @MainActor (UIButton) -> Void
		) {
			var config = UIButton.Configuration.plain()
			let label = kind.title
			config.image = UIImage(systemName: kind.symbol(active: active))
			config.imagePadding = ContentActionStyle.iconSpacing
			config.title = count.map(FormatUtils.viewCount) ?? label
			let inset = ContentActionStyle.horizontalInset
			config.contentInsets = .init(top: 0, leading: inset, bottom: 0, trailing: inset)
			let margin = (ContentActionStyle.rowHeight - ContentActionStyle.capsuleHeight) / 2
			config.background.backgroundInsets = .init(top: margin, leading: 0, bottom: margin, trailing: 0)
			config.cornerStyle = .capsule
			let tint = UIColor(accent)
			config.baseForegroundColor = active ? tint : .label
			config.background.backgroundColor = ContentActionStyle.fill(active: active, accent: tint)
			config.background.strokeColor = ContentActionStyle.stroke(active: active, accent: tint)
			config.background.strokeWidth = AppStroke.hairlineWidth
			let font = ContentActionStyle.font(horizontal: true, active: active, traits: scroll.traitCollection)
			config.preferredSymbolConfigurationForImage = .init(pointSize: 17, weight: active ? .semibold : .regular)
			config.titleTextAttributesTransformer = .init { incoming in
				var result = incoming
				result.font = font
				return result
			}
			let button: ActionButton
			if let existing = stack.arrangedSubviews.dropFirst(index).first as? ActionButton {
				button = existing
			} else {
				button = ActionButton(type: .custom)
				button.addAction(UIAction { [weak button] _ in
					if let button { button.invoke?(button) }
				}, for: .touchUpInside)
				stack.addArrangedSubview(button)
			}
			index += 1
			let animate = scroll.window != nil && !UIAccessibility.isReduceMotionEnabled
			if animate, button.accessibilityTraits.contains(.selected) != active, let image = config.image {
				button.imageView?.setSymbolImage(image, contentTransition: .replace)
			}
			if animate, let previous = button.count, let count, previous != count,
			   button.configuration?.title != config.title {
				let transition = CATransition()
				transition.type = .push
				transition.subtype = count > previous ? .fromTop : .fromBottom
				transition.duration = 0.2
				button.titleLabel?.layer.add(transition, forKey: "article.count")
			}
			button.configuration = config
			button.count = count
			button.accessibilityLabel = label
			button.accessibilityValue = count.map(FormatUtils.viewCount)
			if active { button.accessibilityTraits.insert(.selected) }
			else { button.accessibilityTraits.remove(.selected) }
			button.isEnabled = !busy
			button.invoke = action
		}

		addButton(.like, active: liked,
				  count: likeCount, busy: likeBusy) { _ in
			guard let source else { return }
			Task { await model.toggleLike(from: source) }
		}
		addButton(.coin, active: coined,
				  count: coinCount > 0 ? coinCount : nil, busy: mutating) { button in
			guard let source else { return }
			guard remainingCoins >= 2 else {
				Task { await model.giveCoin(count: 1, from: source) }
				return
			}
			let alert = UIAlertController(title: String(localized: "Coin this article"), message: nil, preferredStyle: .actionSheet)
			alert.addAction(UIAlertAction(title: String(localized: "Give 1 Coin"), style: .default) { _ in
				Task { await model.giveCoin(count: 1, from: source) }
			})
			alert.addAction(UIAlertAction(title: String(localized: "Give 2 Coins"), style: .default) { _ in
				Task { await model.giveCoin(count: 2, from: source) }
			})
			alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
			Self.present(alert, from: button)
		}
		addButton(.favorite, active: favorited,
				  count: favoriteCount > 0 ? favoriteCount : nil, busy: mutating) { _ in
			guard let source else { return }
			Task { await model.toggleFavorite(from: source) }
		}
		addButton(.share) { button in
			Self.present(UIActivityViewController(activityItems: [url], applicationActivities: nil), from: button)
		}
		scroll.state = self
	}

	@MainActor
	private static func present(_ controller: UIViewController, from button: UIButton) {
		guard button.window != nil else { return }
		var responder: UIResponder? = button
		while let current = responder {
			if let presenter = current as? UIViewController {
				guard presenter.presentedViewController == nil else { return }
				controller.popoverPresentationController?.sourceView = button
				controller.popoverPresentationController?.sourceRect = button.bounds
				presenter.present(controller, animated: true)
				return
			}
			responder = current.next
		}
	}
}

@MainActor
@Observable
final class ArticleCommentPresentation {
	private let account: BlocklistManager.AccountSource?

	init(account: BlocklistManager.AccountSource?) {
		self.account = account
	}

	var isCurrentAccount: Bool { account == BlocklistManager.AccountSource.capture() }

	@ObservationIgnored weak var page: ArticleReaderPageController?
	var showingThread = false
}

private struct ArticleHeaderFingerprint: Hashable, Sendable {
	let content: ArticleReaderHeader.Content
	let relationship: DetailAuthorRelationship.Presentation
	let scope: DetailAuthorRelationship.Scope?
	let accent: Color
	let source: ArticleReaderViewModel.SourceReceipt?
	let accessibilitySize: Bool
}

private struct ArticleBlockFingerprint: Hashable, Sendable {
	let block: ArticleBlock
	let imageIndex: Int?
	let typography: ArticleTypographySnapshot
	let source: ArticleReaderViewModel.SourceReceipt?
	let accent: Color
}

private struct ArticleCommentRowFingerprint: Hashable, Sendable {
	let source: ArticleReaderViewModel.SourceReceipt?
	let upMid: Int?
	let filterRevision: UInt64
}

private struct ArticleFooterFingerprint: Hashable, Sendable {
	let source: ArticleReaderViewModel.SourceReceipt?
	let receipt: ArticleReaderViewModel.CommentListReceipt?
	let commentsClosed, isLoading, isEmpty, hasLoaded: Bool
	let failure: CommentLoadFeedback.Failure?
}

// MARK: - Comment feed and iPad landscape split

struct ArticleFeedLayout {
	static let readingWidth: CGFloat = 680
	static let readingInset = AppSpacing.row

	var maxContentWidth: CGFloat?
	var horizontalInset: CGFloat
	var bottomClearance: CGFloat
	var ignoresBottomSafeArea: Bool
	var headerSpacing: CGFloat
	var topInset: CGFloat

	static func singleColumn(composerVisible: Bool, composerExpanded: Bool = false) -> ArticleFeedLayout {
		ArticleFeedLayout(
			maxContentWidth: readingWidth,
			horizontalInset: readingInset,
			bottomClearance: composerVisible ? (composerExpanded ? 140 : 88) : AppSpacing.l,
			ignoresBottomSafeArea: true,
			headerSpacing: AppSpacing.l,
			topInset: AppSpacing.l
		)
	}

	static func companion(composerVisible: Bool, composerExpanded: Bool = false) -> ArticleFeedLayout {
		ArticleFeedLayout(
			maxContentWidth: nil,
			horizontalInset: 20,
			bottomClearance: composerVisible ? (composerExpanded ? 144 : 96) : AppSpacing.l,
			ignoresBottomSafeArea: false,
			headerSpacing: 14,
			topInset: AppSpacing.m
		)
	}
}

private extension ArticleReaderPageController {
	private static func articleComposer(_ capture: ArticleSourceCapture) -> CommentFeedPageController.Composer? {
		guard let source = capture.source, !capture.presentation.showingThread else { return nil }
		let model = capture.model
		return model.commentComposer.configuration(
			bezelAware: false, reduceTransparency: capture.reduceTransparency, animated: capture.animated,
			isCurrent: { sourceIsCurrent(capture) && capture.presentation.isCurrentAccount && !model.commentsClosed },
			isVisible: { !capture.presentation.showingThread }
		) { request in
			await model.postComment(message: request.message, root: request.target, parent: request.target,
									pictures: request.pictures, expectedSource: source)
		}
	}

	private static func commentConfiguration(capture: ArticleSourceCapture) -> UIKitCommentFeedConfiguration {
		let model = capture.model
		let receipt = model.commentListReceipt
		let source = capture.source
		let requestedCvid = capture.requestedCvid
		let showsComments = !model.blocks.isEmpty && !model.commentsClosed
		let showsInitialSkeletons = showsComments
			&& model.comments.isEmpty
			&& (model.isLoadingComments
				|| (!model.commentFeedback.hasLoaded && model.commentFeedback.failure == nil && model.isLoading))
		let visibleComments = CommentDisplayPipeline.visibleComments(
			from: model.comments,
			upMid: model.info?.mid
		)
		let rowFingerprint = AnyHashableSendable(ArticleCommentRowFingerprint(
			source: source, upMid: model.info?.mid, filterRevision: LocalContentFilterStore.shared.revision
		))
		let commentRows: UIKitCommentFeedConfiguration.Rows? = showsComments
			? UIKitCommentFeedConfiguration.Rows(
				series: receipt?.lineage ?? UUID(),
				comments: visibleComments,
				extra: rowFingerprint,
				makeRow: { comment in commentRow(comment, capture: capture) }
			)
			: nil
		let footerState = articleFooterState(model: model, source: source, showsInitialSkeletons: showsInitialSkeletons)
		let footerView: (@MainActor () -> UIView)?
		if let state = footerState {
			footerView = { articleFooterView(for: state, capture: capture, receipt: receipt) }
		} else {
			footerView = nil
		}
		return UIKitCommentFeedConfiguration(
			rows: commentRows,
			nativeFooter: footerView,
			footerFingerprint: footerState.map(AnyHashableSendable.init),
			skeletonCount: showsInitialSkeletons ? 6 : 0,
			showsItemDividers: true,
			dividerLeadingInset: 48,
			itemSpacing: AppSpacing.l,
			keyboardDismissMode: .interactive,
			thresholdOffset: 4,
			onRefresh: {
				guard capture.isCurrent,
					  let currentSource = model.source(for: requestedCvid),
					  let request = model.prepareCommentRefresh(from: currentSource) else { return false }
				await model.performCommentRequest(request)
				return false
			},
			onWillDisplayItemAt: { _ in
				guard capture.isCurrent, let source,
					  model.source(for: requestedCvid) == source,
					  let request = model.prepareMoreComments(from: receipt) else { return }
				Task { await model.performCommentRequest(request) }
			}
		)
	}

	static func readerContent(_ capture: ArticleSourceCapture, context: CommentFeedContext) -> ArticleReaderContent? {
		let model = capture.model
		guard !model.parseFailed || model.isLoading else { return nil }
		let composerVisible = capture.presentation.isCurrentAccount && capture.source != nil
			&& AuthManager.shared.isLoggedIn && !model.blocks.isEmpty && !model.commentsClosed
		return ArticleReaderContent(
			article: articleHeaderItems(capture: capture),
			inlineHeading: model.blocks.isEmpty ? nil : inlineHeading(total: model.commentTotal),
			comments: commentConfiguration(capture: capture),
			composer: composerVisible ? articleComposer(capture) : nil,
			total: model.commentTotal,
			sort: model.commentsClosed || capture.source == nil ? nil : model.commentSort,
			onSort: { sort in
				guard sourceIsCurrent(capture), let source = capture.source,
					  let request = model.prepareCommentSort(sort, from: source) else { return }
				Task { await model.performCommentRequest(request) }
			}
		)
	}
}

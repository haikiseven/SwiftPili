import Observation
import UIKit

struct CommentThreadTarget: Identifiable {
	struct Identity: Hashable {
		let oid: Int
		let type: Int
		let rootRpid: Int
	}

	let oid: Int
	let type: Int
	let root: CommentResult.CommentItem
	var highlightRpid: Int?

	var id: Identity { Identity(oid: oid, type: type, rootRpid: root.rpid) }
}

@MainActor
final class CommentThreadPageController: CommentFeedPageController, UIKitCollectionControllable {
	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = (content?.isStandalonePage ?? true) ? .systemBackground : .clear
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {}

	private let linkLifetime = ContentLinkLifetime()
	private let linkFeedback = ContentLinkFeedbackController()
	private var linkController: ContentLinkController?
	private var ownsLinkScope = false

	struct Input {
		let target: CommentThreadTarget
		var upMid: Int?
		var isStandalonePage = true
		var header: CommentThreadHeader?
		var retainedStore: CommentThreadStore?
		var onAvatarTap: ((Int) -> Void)?
		var onComposerExpansionChanged: ((Bool) -> Void)?
		var isNavigationCurrent: () -> Bool = { true }
		var navigationSession: CommentThreadNavigationSession?
		var presentsUndo = true
	}

	func display(_ input: Input, environment: CommentFeedEnvironment, animated: Bool, window: UIWindow? = nil,
				 nativeStack: Bool = false, parentLink: ContentLinkContext? = nil,
				 noticeCenter: AppNoticeCenter? = nil) {
		let target = input.target
		let scopedEnvironment = updateLinkScope(nativeStack: nativeStack, parent: parentLink,
												environment: environment, noticeCenter: noticeCenter)
		let bezelAware = CommentThreadContent.usesBezelInsets(
			standalone: input.isStandalonePage, regularWidth: environment.snapshot.horizontalSizeClass == .regular,
			window: window ?? viewIfLoaded?.window ?? AppWindowMetrics.current
		)
		let content = CommentThreadContent(
			thread: input.retainedStore ?? localStore(for: target.id),
			threadContext: .init(oid: target.oid, root: target.root, type: target.type),
			highlightRpid: target.highlightRpid, upMid: input.upMid, isStandalonePage: input.isStandalonePage,
			header: input.header, onAvatarTap: input.onAvatarTap,
			onComposerExpansionChanged: input.onComposerExpansionChanged, isNavigationCurrent: input.isNavigationCurrent,
			navigationSession: input.navigationSession, bezelAware: bezelAware, animated: animated,
			presentsUndo: input.presentsUndo
		)
		update(content, environment: scopedEnvironment)
		// The reply stack owns the embedded background. Clearing it on refresh
		// exposes the comment list beneath the drawer during push and pop.
		if input.isStandalonePage {
			viewIfLoaded?.backgroundColor = .systemBackground
		}
	}

	private func updateLinkScope(nativeStack: Bool, parent: ContentLinkContext?,
								 environment: CommentFeedEnvironment,
								 noticeCenter: AppNoticeCenter?) -> CommentFeedEnvironment {
		guard nativeStack, let coordinator = environment.coordinator else {
			if ownsLinkScope {
				linkController?.cancel(lifetimeID: linkLifetime.id)
				linkFeedback.detach()
				linkLifetime.deactivate()
				linkController = nil
				ownsLinkScope = false
			}
			return environment
		}

		linkLifetime.activate()
		let context = linkLifetime.capture().guarded { [weak self] in
			self?.content?.navigationAllowsInteraction == true
		}
		let origin = parent?.joining(context, presentsFeedback: true) ?? context
		linkController = coordinator.contentLinks
		ownsLinkScope = true

		var scoped = environment
		scoped.openURL = { [weak self, weak coordinator, upstream = environment.openURL, origin] url in
			guard origin.isCurrent(), let coordinator else { return }
			if BiliURLParser.handlesContent(url) {
				_ = coordinator.openContentURL(url, context: origin) { [weak self] in
					self?.dismissComposer()
				}
			} else {
				if EmoteText.seekSeconds(from: url) == nil { self?.dismissComposer() }
				upstream?(url)
			}
		}
		linkFeedback.mount(on: self, notices: noticeCenter ?? .shared, links: coordinator.contentLinks,
						   context: origin, bottomPadding: 64)
		return scoped
	}

	private var content: CommentThreadContent?
	private var environment = CommentFeedEnvironment()
	private let listBinder = ObservationBinder<UIKitCommentFeedConfiguration?>()
	private let editorBinder = ObservationBinder<Composer?>()
	private let preview = CommentPagePreview()
	private var undoHost: ContentFilterUndoToastHost?
	private var local: (id: CommentThreadTarget.Identity, account: UUID, store: CommentThreadStore)?
	private var navigationCurrent: (() -> Bool)?
	private var avatarTap: ((Int) -> Void)?
	private var expansionChanged: ((Bool) -> Void)?

	func localStore(for id: CommentThreadTarget.Identity) -> CommentThreadStore {
		let account = AuthManager.shared.sessionGeneration
		if let local, local.id == id, local.account == account { return local.store }
		let store = CommentThreadStore()
		local = (id, account, store)
		return store
	}

	func update(_ input: CommentThreadContent, environment: CommentFeedEnvironment) {
		if input.thread !== local?.store { local = nil }
		var next = input
		next.reduceTransparency = environment.snapshot.accessibilityReduceTransparency
		if let content, content.matches(input), content.editor.isCurrent {
			next.editor = content.editor
		} else {
			content?.editor.retire()
			if !next.editor.isCurrent { next.editor = CommentThreadEditor() }
			preview.dismiss()
		}
		// A diffable cell can keep its configuration across an environment-only update.
		// Route its actions through the current input without resetting focus or marked text.
		let editor = next.editor
		navigationCurrent = input.isNavigationCurrent
		avatarTap = input.onAvatarTap
		expansionChanged = input.onComposerExpansionChanged
		next.isNavigationCurrent = { [weak self] in
			self?.content?.editor === editor && self?.navigationCurrent?() == true
		}
		next.onAvatarTap = { [weak self] mid in
			guard mid > 0, let self, let current = self.content,
				  current.editor === editor, current.navigationAllowsInteraction else { return }
			if let avatarTap = self.avatarTap {
				avatarTap(mid)
			} else {
				current.dismissComposer()
				let root = current.threadContext.root
				let comment = root.mid == mid ? root : current.thread.replies.first { $0.mid == mid }
				if let comment, Int(comment.member.mid) == mid {
					UserSpaceSeedCache.seedProfile(mid: mid, name: comment.member.uname, face: comment.member.avatar)
				}
				self.environment.coordinator?.navigate(to: .userSpace(mid))
			}
		}
		next.onComposerExpansionChanged = { [weak self] expanded in
			guard self?.content?.editor === editor else { return }
			self?.expansionChanged?(expanded)
		}
		next.onPreview = { [weak self] item in
			guard let self, self.content?.editor === editor, self.content?.navigationAllowsInteraction == true else { return }
			self.preview.show(item, from: self)
		}
		self.content = next
		self.environment = environment
		refreshList()
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		guard panelActive else { return }
		if listBinder.isSuspended { listBinder.resume(forceApply: true) }
		if editorBinder.isSuspended { editorBinder.resume(forceApply: true) }
	}

	override func setPanelActive(_ active: Bool) {
		guard panelActive != active else { return }
		super.setPanelActive(active)
		if active {
			// The host applies the current thread immediately after activating the panel.
			listBinder.stop()
			editorBinder.stop()
		} else {
			listBinder.suspend()
			editorBinder.suspend()
		}
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		listBinder.suspend()
		editorBinder.suspend()
	}

	private func refreshList() {
		guard content != nil else { return }
		if listBinder.isActive {
			if !listBinder.isSuspended {
				listBinder.invalidate(forceApply: true)
			}
			return
		}
		listBinder.start(derive: { [weak self] in
			self?.content?.feedConfiguration()
		}, apply: { [weak self] config, _ in
			guard let self, let config, let content = self.content else { return }
			let loader = CommentThreadLoader.Input(
				store: content.thread,
				context: content.threadContext,
				target: content.highlightRpid,
				owner: ObjectIdentifier(content.editor),
				isCurrent: { content.navigationAllowsInteraction }
			)
			let composer = self.observeEditor()
			self.apply(
				config: config,
				environment: self.environment,
				header: content.header.map(Header.thread),
				locating: false,
				bottomInset: 0,
				thread: loader,
				composer: composer
			)
			self.updateUndoHost(content, hasComposer: composer != nil)
		})
	}

	private func updateUndoHost(_ content: CommentThreadContent, hasComposer: Bool) {
		guard content.presentsUndo, content.navigationAllowsInteraction else {
			removeUndoHost()
			return
		}
		let host = undoHost ?? ContentFilterUndoToastHost(center: .shared)
		if undoHost == nil {
			undoHost = host
			host.translatesAutoresizingMaskIntoConstraints = false
			view.addSubview(host)
			NSLayoutConstraint.activate([
				host.leadingAnchor.constraint(equalTo: view.leadingAnchor),
				host.trailingAnchor.constraint(equalTo: view.trailingAnchor),
				host.topAnchor.constraint(equalTo: view.topAnchor),
				host.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
			])
		}
		host.configure(bottomPadding: hasComposer ? 92 : 24, reduceTransparency: content.reduceTransparency,
					   reduceMotion: !content.animated)
		view.bringSubviewToFront(host)
	}

	private func removeUndoHost() {
		undoHost?.dismantle()
		undoHost?.removeFromSuperview()
		undoHost = nil
	}

	private func observeEditor() -> Composer? {
		guard !editorBinder.isSuspended else { return nil }
		var latest: Composer?
		var isInitial = true
		editorBinder.start(derive: { [weak self] in
			self?.content?.composerConfiguration(dismissIfUnavailable: false)
		}, apply: { [weak self] composer, _ in
			latest = composer
			if composer == nil, let current = self?.content, current.editor.isExpanded {
				current.dismissComposer()
			}
			guard !isInitial, let self else { return }
			self.applyComposer(composer, style: self.environment.snapshot.colorScheme)
		})
		isInitial = false
		return latest
	}

	func dismissComposer() {
		content?.dismissComposer()
	}

	override func tearDown() {
		listBinder.stop()
		editorBinder.stop()
		content?.editor.retire()
		content = nil
		local = nil
		navigationCurrent = nil
		avatarTap = nil
		expansionChanged = nil
		environment = .init()
		if ownsLinkScope {
			linkController?.cancel(lifetimeID: linkLifetime.id)
			linkLifetime.deactivate()
			linkController = nil
			ownsLinkScope = false
		}
		linkFeedback.detach()
		removeUndoHost()
		preview.dismiss()
		super.tearDown()
	}
}

@MainActor
@Observable
final class CommentThreadEditor {
	private let account = AuthManager.shared.sessionGeneration
	let focus = CommentComposerFocus()
	private(set) var isRetired = false
	var isCurrent: Bool { !isRetired && account == AuthManager.shared.sessionGeneration }
	var isExpanded: Bool { focus.command?.action == .request && !isRetired }

	@ObservationIgnored private var pageTask: Task<Void, Never>?
	@ObservationIgnored private var receipt: CommentThreadStore.ListReceipt?
	@ObservationIgnored private var listID = UUID()

	func listIdentity(for next: CommentThreadStore.ListReceipt?) -> UUID {
		if receipt != next {
			receipt = next
			listID = UUID()
		}
		return listID
	}

	func load(_ request: CommentThreadStore.PreparedPage, in store: CommentThreadStore) {
		pageTask?.cancel()
		pageTask = Task { await store.perform(request) }
	}

	func retire() {
		isRetired = true
		pageTask?.cancel()
		pageTask = nil
	}
}

@MainActor
struct CommentThreadContent {
	let thread: CommentThreadStore
	let threadContext: CommentThreadStore.Context
	var highlightRpid: Int?
	var upMid: Int?
	var isStandalonePage = true
	var header: CommentThreadHeader? = nil
	var onAvatarTap: ((Int) -> Void)?
	var onComposerExpansionChanged: ((Bool) -> Void)? = nil
	var isNavigationCurrent: () -> Bool = { true }
	var navigationSession: CommentThreadNavigationSession?
	var onPreview: (ImagePreviewItem) -> Void = { _ in }
	var bezelAware = false
	var reduceTransparency = false
	var animated = true
	var presentsUndo = false
	var editor = CommentThreadEditor()
	private var rootComment: CommentResult.CommentItem { threadContext.root }

	func matches(_ other: Self) -> Bool {
		thread === other.thread && threadContext.oid == other.threadContext.oid
			&& threadContext.type == other.threadContext.type && rootComment.rpid == other.rootComment.rpid
			&& navigationSession === other.navigationSession
	}

	private struct ComposerCapture {
		let store: CommentThreadStore
		let source: CommentThreadStore.Context
		let context: CommentComposerUploadOwner.Context
	}
	var navigationAllowsInteraction: Bool {
		editor.isCurrent && navigationSession?.isActive != false && isNavigationCurrent()
	}

	private var composerVisible: Bool {
		AuthManager.shared.isLoggedIn && threadContext.oid > 0 && !thread.commentsClosed
	}

	func feedConfiguration() -> UIKitCommentFeedConfiguration {
		_ = navigationAllowsInteraction
		let composer = composerCapture
		let listReceipt = thread.listReceipt
		let listID = editor.listIdentity(for: listReceipt)
		let fingerprint = AnyHashableSendable(ThreadRowFingerprint(
			composer: composer.context, upMid: upMid, canReply: AuthManager.shared.isLoggedIn && !thread.commentsClosed,
			listID: listID, filterRevision: LocalContentFilterStore.shared.revision
		))
		let headerItems = threadHeaderItems(composer: composer, fingerprint: fingerprint)
		let visibleReplies = CommentDisplayPipeline.visibleComments(from: thread.replies, upMid: upMid)
		let replyRows = UIKitCommentFeedConfiguration.Rows(
			series: listID,
			comments: visibleReplies,
			extra: fingerprint,
			prefetchAvatarPointSize: 30,
			makeRow: { reply in replyRow(reply, composer: composer, receipt: listReceipt) }
		)
		let showsInitialSkeletons = !thread.commentsClosed
			&& thread.replies.isEmpty
			&& (thread.isLoading || (!thread.loadFeedback.hasLoaded && thread.loadFeedback.failure == nil))
		let hasMoreReplies = thread.totalReplies.map { thread.replies.count < $0 } ?? !thread.loadFeedback.hasLoaded
		let showsFooter = !showsInitialSkeletons && (
			thread.commentsClosed || thread.isLoading || thread.loadFeedback.failure != nil
				|| thread.replies.isEmpty || hasMoreReplies
		)
		let nativeFooter = nativeFooterView(isVisible: showsFooter, hasMore: hasMoreReplies, receipt: listReceipt)

		return UIKitCommentFeedConfiguration(
			headerItems: headerItems,
			rows: replyRows,
			nativeFooter: nativeFooter,
			footerFingerprint: showsFooter ? AnyHashableSendable(ThreadFooterFingerprint(
				listID: listID,
				commentsClosed: thread.commentsClosed,
				hasLoaded: thread.loadFeedback.hasLoaded,
				failure: thread.loadFeedback.failure,
				isLoading: thread.isLoading,
				isEmpty: thread.replies.isEmpty,
				hasMore: hasMoreReplies
			)) : nil,
			skeletonCount: showsInitialSkeletons ? 4 : 0,
			scrollToPosition: .centeredVertically,
			showsItemDividers: true,
			dividerLeadingInset: 40,
			itemSpacing: 8,
			headerSpacing: 8,
			horizontalInset: AppSpacing.l,
			topInset: AppSpacing.l,
			bottomClearance: composerVisible ? (isStandalonePage ? 88 : 112) : AppSpacing.l,
			ignoresBottomSafeArea: true,
			keyboardDismissMode: .interactive,
			thresholdOffset: 4,
			onRefresh: {
				guard navigationAllowsInteraction, thread.listReceipt == listReceipt,
					  let request = thread.prepareRefresh(in: threadContext) else { return false }
				await thread.perform(request)
				return false
			},
			onWillDisplayItemAt: { _ in
				guard navigationAllowsInteraction, thread.loadFeedback.failure == nil,
					  let request = thread.prepareMore(in: threadContext, from: listReceipt) else { return }
				editor.load(request, in: thread)
			}
		)
	}

	func composerConfiguration(dismissIfUnavailable: Bool = true) -> CommentFeedPageController.Composer? {
		guard composerVisible, navigationAllowsInteraction else {
			if dismissIfUnavailable { dismissComposer() }
			return nil
		}
		let composer = composerCapture
		let activation = editor.focus.command?.id
		let draft = composer.store.draftAccess(in: composer.source, expected: composer.context)
		let current = { editor.focus.command?.id == activation && composerCanInteract(composer) && draft.isEditorCurrent() }
		let canEdit = { editor.isExpanded && current() }
		let panel = CommentComposerPanelConfiguration(
			text: draft.text, pictures: draft.pictures,
			placeholder: CommentComposerBar.replyPlaceholder(
				to: thread.replyTarget?.member.uname ?? rootComment.member.uname
			),
			replyBanner: thread.replyTarget.map { CommentComposerBar.replyBannerText(for: $0.member.uname) },
			isSending: thread.isSending, sendError: nil,
			sendFeedback: composerCanInteract(composer) ? thread.sendFeedback : nil,
			cooldownDeadline: thread.sendCooldown.deadline, focusCommand: editor.focus.command,
			autoFocusOnAppear: editor.isExpanded && !thread.isSending,
			reduceTransparency: reduceTransparency, uploadScope: draft.uploadScope,
			isInteractionCurrent: canEdit, savedSelection: draft.selection, readPictures: { draft.pictures },
			onTextChange: { if canEdit() { draft.text = $0 } },
			onPicturesChange: { draft.pictures = $0 },
			onSelectionChange: { if canEdit() { draft.selection = $0 } },
			onCancelReply: {
				guard canEdit() else { return }
				composer.store.cancelReply(in: composer.source)
				if composer.store.commentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
				   composer.store.commentPictures.isEmpty { dismissComposer() }
			},
			onCollapse: { if canEdit() { dismissComposer() } },
			onSend: {
				guard canEdit() else { return }
				thread.sendReply(in: threadContext, expectedComposer: composer.context) {
					if canEdit() { dismissComposer() }
				}
			},
			onCheckDelivery: {
				guard canEdit() else { return }
				dismissComposer()
				if let request = composer.store.prepareRefresh(in: composer.source) {
					Task {
						let result = await composer.store.perform(request)
						guard result.signature != nil, composerCanInteract(composer), draft.isEditorCurrent() else { return }
						composer.store.acknowledgeDeliveryCheck(in: composer.source, expected: composer.context)
					}
				}
			}
		)
		return .init(panel: panel, source: composer.context.sourceIdentity, account: AuthManager.shared.sessionGeneration,
					 expanded: editor.isExpanded, bezelAware: bezelAware, animated: animated) {
			guard current(), !editor.isExpanded else { return }
			expandComposer()
		}
	}

	private func expandComposer() {
		let wasExpanded = editor.isExpanded
		editor.focus.request()
		if !wasExpanded { onComposerExpansionChanged?(true) }
	}

	func dismissComposer() {
		guard editor.isExpanded else { return }
		editor.focus.dismiss()
		onComposerExpansionChanged?(false)
	}

	private func threadHeaderItems(composer: ComposerCapture, fingerprint: AnyHashableSendable) -> [UIKitCommentFeedItem] {
		let rootItem = UIKitCommentFeedItem(comment: rootComment, extraFingerprint: fingerprint, nativeRow: {
			CommentRowView(
				comment: rootComment, upMid: upMid, showsInlineReplies: false, bypassContentFilter: true,
				onReply: { _ in beginReply(to: nil, from: composer) },
				onImageTap: onPreview, onAvatarTap: onAvatarTap
			)
		})
		let subheaderFingerprint = ThreadSubheaderFingerprint(
			replyTotal: rootComment.rcount + thread.postedCount
		)
		let subheaderItem = UIKitCommentFeedItem(
			id: "thread-replies-header", fingerprint: subheaderFingerprint,
			nativeView: { CommentThreadHeader.makeSubtitle(count: rootComment.rcount + thread.postedCount) }
		)
		return [rootItem, subheaderItem]
	}

	private func nativeFooterView(isVisible: Bool, hasMore: Bool, receipt: CommentThreadStore.ListReceipt?) -> (@MainActor () -> UIView)? {
		guard isVisible else { return nil }
		return { threadFooterView(hasMore: hasMore, receipt: receipt) }
	}

	private func threadFooterView(hasMore: Bool, receipt: CommentThreadStore.ListReceipt?) -> UIView {
		if thread.commentsClosed {
			CommentLoadFeedbackView.closed("Replies are unavailable", symbol: "bubble.left.and.bubble.right")
		} else {
			CommentLoadFeedbackView(
				feedback: thread.loadFeedback,
				isLoading: thread.isLoading,
				isEmpty: thread.replies.isEmpty,
				hasMore: hasMore,
				retry: {
					guard navigationAllowsInteraction, thread.listReceipt == receipt,
						  let request = thread.prepareRetry(in: threadContext) else { return }
					editor.load(request, in: thread)
				}
			).makeView()
		}
	}

	private func replyRow(_ reply: CommentResult.CommentItem, composer: ComposerCapture,
						  receipt: CommentThreadStore.ListReceipt?) -> CommentRowView {
		let active = {
			navigationAllowsInteraction && thread.listReceipt == receipt && thread.replies.contains { $0.rpid == reply.rpid }
		}
		return CommentRowView(
			comment: reply, upMid: upMid, showsInlineReplies: false,
			onReply: AuthManager.shared.isLoggedIn && !thread.commentsClosed ? { _ in
				if active() { beginReply(to: reply, from: composer) }
			} : nil,
			onImageTap: { if active() { onPreview($0) } },
			onAvatarTap: { if active() { onAvatarTap?($0) } },
			onDelete: { if active() { thread.removeReply(rpid: reply.rpid) } },
			avatarSize: 30, showsPinned: false, isThreadReply: true,
			threadRootID: rootComment.rpid
		)
	}

	// MARK: - In-place reply composer

	private func beginReply(to target: CommentResult.CommentItem?, from captured: ComposerCapture) {
		guard composerCanInteract(captured) else { return }
		captured.store.beginReply(to: target, in: captured.source)
		expandComposer()
	}
}

private extension CommentThreadContent {
	private var composerCapture: ComposerCapture {
		ComposerCapture(
			store: thread, source: threadContext, context: thread.composerContext
		)
	}

	private func composerIsCurrent(_ captured: ComposerCapture) -> Bool {
		captured.store.composerIsCurrent(in: captured.source, expected: captured.context)
	}

	private func composerCanInteract(_ captured: ComposerCapture) -> Bool {
		navigationAllowsInteraction && composerIsCurrent(captured) && !captured.store.commentsClosed
	}

}

private struct ThreadRowFingerprint: Hashable, Sendable {
	let composer: CommentComposerUploadOwner.Context
	let upMid: Int?
	let canReply: Bool
	let listID: UUID
	let filterRevision: UInt64
}

private struct ThreadSubheaderFingerprint: Hashable, Sendable {
	let replyTotal: Int
}

private struct ThreadFooterFingerprint: Hashable, Sendable {
	let listID: UUID
	let commentsClosed: Bool
	let hasLoaded: Bool
	let failure: CommentLoadFeedback.Failure?
	let isLoading: Bool
	let isEmpty: Bool
	let hasMore: Bool
}


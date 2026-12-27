import Observation
import UIKit

@MainActor
final class DynamicCommentPageController: CommentFeedPageController {
	struct Presentation {
		let total: Int
		let sort: CommentSort?
		let footer: CommentListFooter.State

		@MainActor init(_ session: DynamicCommentSession) {
			total = session.total
			sort = session.source == nil || session.closed ? nil : session.sort
			footer = .init(commentsClosed: session.closed, showsInitialSkeletons: session.showsSkeletons,
						   feedback: session.feedback, isLoading: session.isLoading, isEmpty: session.comments.isEmpty,
						   hasMore: session.hasMore, lineage: session.lineage)
		}
	}

	private struct Snapshot {
		let presentation: Presentation
		let rows: UIKitCommentFeedConfiguration.Rows?
		let visible: Bool
	}

	let state: DynamicCommentPageState
	private var session: DynamicCommentSession { state.session }
	private(set) var actions: DynamicCommentPageState.Actions?
	private let feedBinder = ObservationBinder<Snapshot?>()
	private var currentUpMid: Int?
	private var currentAnimated = false
	private var currentEnvironment = CommentFeedEnvironment()
	private let preview = CommentPagePreview()
	var isCurrent: Bool { session.owns(self) }

	convenience init(session: DynamicCommentSession) {
		self.init(state: DynamicCommentPageState(session: session))
	}

	init(state: DynamicCommentPageState) {
		self.state = state
		super.init(nibName: nil, bundle: nil)
		session.attach(self)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override var unavailableContent: UIContentUnavailableConfiguration? {
		guard session.source == nil else { return nil }
		var message = UIContentUnavailableConfiguration.empty()
		message.image = UIImage(systemName: "bubble.left.and.exclamationmark.bubble.right")
		message.text = String(localized: "Comments Unavailable")
		message.secondaryText = String(localized: "This post does not expose a comment thread.")
		return message
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		if feedBinder.isSuspended {
			feedBinder.resume(forceApply: true)
		}
		state.resumeComposerObservation()
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		if isCurrent { session.start() }
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		feedBinder.suspend()
		state.suspendComposerObservation()
	}

	func showPreview(_ item: ImagePreviewItem) {
		if let action = actions?.preview { action(item) }
		else { preview.show(item, from: self) }
	}

	func update(upMid: Int?, animated: Bool, environment: CommentFeedEnvironment, actions: DynamicCommentPageState.Actions) {
		guard isCurrent else { return }
		self.actions = actions
		currentUpMid = upMid
		currentAnimated = animated
		currentEnvironment = environment
		if feedBinder.isActive {
			if !feedBinder.isSuspended {
				feedBinder.invalidate(forceApply: true)
			}
			return
		}
		feedBinder.start(derive: { [weak self] in
			guard let self, self.isCurrent else { return nil }
			return Snapshot(
				presentation: Presentation(self.session),
				rows: self.state.feedRows(upMid: self.currentUpMid, page: self),
				visible: self.state.canCompose
			)
		}, apply: { [weak self] snapshot, _ in
			guard let self, let snapshot, self.isCurrent else { return }
			let env = self.currentEnvironment
			let composer = self.state.observeComposer(self, snapshot: env.snapshot, animated: self.currentAnimated)
			self.apply(snapshot.presentation, rows: snapshot.rows, composerVisible: snapshot.visible,
					   environment: env, anchors: self.state.replies.presentation.anchors, composer: composer) { [weak self] in
				guard let self, self.isCurrent, self.state.replies.target == nil else { return }
				self.actions?.close()
			}
		})
	}

	func apply(_ state: Presentation, rows: UIKitCommentFeedConfiguration.Rows?, composerVisible: Bool, environment: CommentFeedEnvironment,
			   anchors: CommentZoomAnchors, composer: Composer? = nil, onClose: @escaping () -> Void) {
		let lineage = state.footer.lineage
		let active = { [weak self] in
			guard let self else { return false }
			return self.isCurrent && self.state.replies.target == nil && self.session.lineage == lineage
		}
		let header = CommentSheetListHeader(total: state.total, sortSelection: state.sort, anchors: anchors,
											onSelectSort: { [session] in
			guard active(), !session.closed, state.sort == session.sort else { return }
			session.refresh(sort: $0)
		}, onClose: onClose)
		let footer = CommentListFooter.make(state.footer) { [session] in
			if active() { session.retry(lineage: lineage) }
		}
		let config = UIKitCommentFeedConfiguration(
			rows: rows, nativeFooter: footer.makeView, footerFingerprint: footer.fingerprint,
			skeletonCount: state.footer.showsInitialSkeletons ? 6 : 0, showsItemDividers: true, dividerLeadingInset: 48,
			bottomClearance: composerVisible ? 96 : AppSpacing.l, ignoresBottomSafeArea: true,
			keyboardDismissMode: .interactive,
			onRefresh: { [session] in
				if active() { await session.refresh()?.value }
				return false
			},
			onWillDisplayItemAt: { [session] _ in
				guard active(), session.feedback.failure == nil else { return }
				session.loadNext(lineage: lineage)
			}
		)
		super.apply(config: config, environment: environment, header: .sheet(header), locating: false,
					bottomInset: 0, composer: composer)
	}

	override func tearDown() {
		feedBinder.stop()
		actions = nil
		state.detach(self)
		preview.dismiss()
		if isCurrent { state.draft.resetSource() }
		session.stop(owner: self)
		super.tearDown()
	}
}

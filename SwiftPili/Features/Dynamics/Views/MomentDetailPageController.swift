import Observation
import UIKit

@MainActor
final class MomentDetailPageController: UIViewController, CommentPresentationController, UIKitCollectionControllable {
	#if canImport(UIKit, _version: 9127.0.85)
	@available(iOS 27.1, *)
	override var preferredVerticalBarBehavior: UIVerticalBarBehavior { .disabled }
	#endif

	let dynamicId: String
	let model: MomentDetailViewModel
	let composer = MomentCommentComposerState()
	let account = DynamicsPageAccount.capture()
	private let supportsPadSplit: Bool
	private(set) var section: MomentDetailView.InteractionSection = .comments
	private(set) var single: MomentDetailCollectionViewController?
	private(set) var split: MomentDetailSplitController?
	private var pendingReadingAnchor: DetailReadingAnchor?
	private let preview = DynamicsPreview()
	private let sheet = PageNavigationSheet()
	private let trailing = PageTrailingButton()
	private let detailLinks = ContentLinkLifetime()
	private let principal = MomentPrincipalTitleUIView()
	private let snapshotCache = MomentDetailSnapshotCache()
	private weak var titleOwner: UIViewController?
	private var showsAuthor = false
	private let more = UIBarButtonItem(image: UIImage(systemName: NavigationButtonStyle.more), menu: UIMenu(children: []))
	private var menuState: MenuState?
	private weak var prompt: UIViewController?
	private var deletion: Task<Void, Never>?
	private var loadTask: Task<Void, Never>?
	private var environment = CommentFeedEnvironment()
	private var linkState: ContentLinkStateKey?
	private var reduceMotion = false
	private struct RenderSnapshot {
		let content: MomentDetailCollectionView
		let menu: MenuState
	}

	private var onDismiss: (@MainActor () -> Void)?
	private let renderBinder = ObservationBinder<RenderSnapshot?>()
	private var stopped = false
	var isCurrent: Bool { !stopped && account == .capture() }

	func detailLinkContext(parent: ContentLinkContext?) -> ContentLinkContext {
		let child = detailLinks.capture().guarded { [weak self] in
			guard let self, self.isCurrent else { return false }
			return self.navigationController?.topViewController === self
		}
		return parent?.joining(child, presentsFeedback: false) ?? child
	}

	init(dynamicId: String, supportsPadSplit: Bool = true) {
		self.dynamicId = dynamicId
		self.supportsPadSplit = supportsPadSplit
		model = MomentDetailViewModel(initialDynamicId: dynamicId)
		super.init(nibName: nil, bundle: nil)
		more.accessibilityLabel = NavigationButtonStyle.moreLabel
		more.tintColor = .label
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override func viewDidLoad() {
		super.viewDidLoad()
		view.trackDivisionLayout()
		view.backgroundColor = .systemBackground
		registerForTraitChanges([UITraitHorizontalSizeClass.self]) {
			(page: MomentDetailPageController, _) in page.view.setNeedsLayout()
		}
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		installNavigation()
		if renderBinder.isSuspended { renderBinder.resume(forceApply: true) }
		guard loadTask == nil, isCurrent else { return }
		loadTask = Task { [model, dynamicId, account] in
			guard !Task.isCancelled, account == .capture() else { return }
			await model.load(dynamicId: dynamicId)
			PlayerLog.log(
				"[MomentDetail] load finished: item=\(model.item != nil) comments=\(model.comments.count) "
					+ "additional=\(model.item?.modules?.moduleDynamic?.additional?.type ?? "none")"
			)
		}
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		installNavigation()
		if renderBinder.isSuspended { renderBinder.resume(forceApply: true) }
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		renderBinder.suspend()
	}

	func update(environment: CommentFeedEnvironment, linkState: ContentLinkStateKey?,
				reduceMotion: Bool, dismiss: @escaping @MainActor () -> Void) {
		guard isCurrent else { return }
		self.environment = environment
		self.linkState = linkState
		self.reduceMotion = reduceMotion
		onDismiss = dismiss
		loadViewIfNeeded()
		installNavigation()
		if single != nil || split != nil { render() }
		view.setNeedsLayout()
	}

	override func viewWillLayoutSubviews() {
		super.viewWillLayoutSubviews()
		guard isCurrent, environment.coordinator != nil, view.bounds.width > 0, view.bounds.height > 0 else { return }
		let safe = view.bounds.inset(by: view.safeAreaInsets)
		let sizeClass = view.window == nil ? environment.snapshot.horizontalSizeClass : traitCollection.horizontalSizeClass
		let verticalClass = view.window == nil ? .regular : traitCollection.verticalSizeClass
		let panes = DetailSplitPolicy.panes(in: safe, division: view.activeVerticalDivision, rtl: false)
		let wide = supportsPadSplit && (panes != nil || DetailSplitPolicy.usesSplit(
			isRegularWidth: sizeClass == .regular && verticalClass != .compact,
			supportsPadSplit: supportsPadSplit,
			containerSize: safe.size
		))
		let frame = wide ? safe : view.bounds
		let installed: UIViewController? = wide ? split : single
		if let child = installed {
			child.view.frame = frame
			return
		}
		pendingReadingAnchor = single?.captureDetailAnchor() ?? split?.feed.captureDetailAnchor()
			?? split?.primary.captureDetailAnchor()
		removeContent()
		showAuthor(false, animated: false)
		let child: UIViewController
		if wide {
			let controller = MomentDetailSplitController()
			split = controller
			child = controller
		} else {
			let controller = MomentDetailCollectionViewController()
			single = controller
			child = controller
		}
		addChild(child)
		child.view.frame = frame
		view.addSubview(child.view)
		child.didMove(toParent: self)
		render()
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		guard isCurrent, let anchor = pendingReadingAnchor else { return }
		pendingReadingAnchor = nil
		if let single {
			single.restoreDetailAnchor(anchor)
		} else if let split {
			split.view.layoutIfNeeded()
			if case .item = anchor.key { split.feed.restoreDetailAnchor(anchor) }
			else { split.primary.restoreDetailAnchor(anchor) }
		}
	}

	private func render() {
		guard isCurrent, environment.coordinator != nil else { return }
		if renderBinder.isActive {
			if !renderBinder.isSuspended {
				renderBinder.invalidate(forceApply: true)
			}
			return
		}
		renderBinder.start(derive: { [weak self] in
			guard let self, self.isCurrent, let coordinator = self.environment.coordinator else { return nil }
			let builder = MomentDetailContent(
				page: self,
				viewModel: self.model,
				dynamicId: self.dynamicId,
				composerState: self.composer,
				coordinator: coordinator,
				section: self.section,
				usesSplit: self.split != nil,
				traits: self.environment.snapshot,
				reduceMotion: self.reduceMotion,
				snapshotCache: self.snapshotCache
			)
			let menu = MenuState(
				body: self.model.copyableBodyText,
				mid: self.model.authorMid,
				own: self.model.isOwnMoment,
				deleting: self.deletion != nil
			)
			return RenderSnapshot(content: builder.collection(), menu: menu)
		}, apply: { [weak self] snapshot, _ in
			guard let self, let snapshot else { return }
			let content = snapshot.content
			let menu = snapshot.menu
			let author = content.item?.modules?.moduleAuthor
			self.principal.configure(authorMid: author?.mid, authorName: author?.name, authorFace: author?.face,
									 showsAuthor: self.showsAuthor) { [weak self] in self?.openProfile($0) }
			if menu != self.menuState {
				self.menuState = menu
				self.more.menu = self.makeMenu(menu)
			}
			self.single?.apply(view: content, hostEnvironment: self.environment, linkState: self.linkState, externalBottomSafeAreaInset: 0)
			self.split?.apply(content, environment: .init(linkState: self.linkState), feedEnvironment: self.environment)
		})
	}

	func selectSection(_ next: MomentDetailView.InteractionSection) {
		guard isCurrent, section != next else { return }
		section = next
		render()
		switch next {
		case .forwards where !model.forwardsLoaded:
			Task { [weak self] in
				guard let self, self.isCurrent else { return }
				await self.model.loadMoreForwards()
			}
		case .likes where !model.reactionsLoaded && account.isCurrent:
			Task { [weak self] in
				guard let self, self.isCurrent else { return }
				await self.model.loadMoreReactions()
			}
		default: break
		}
	}

	func showPreview(_ item: ImagePreviewItem) {
		guard isCurrent else { return }
		preview.show(item, from: self)
	}

	func repost() {
		guard isCurrent, let item = model.item else { return }
		guard account.loggedIn else { environment.coordinator?.presentLogin(); return }
		sheet.showRepost(item, from: self, account: account) { [model] text in await model.repost(content: text) }
	}

	func showAuthor(_ next: Bool, animated: Bool) {
		guard showsAuthor != next else { return }
		showsAuthor = next
		principal.setShowsAuthor(next, animated: animated)
	}

	private func installNavigation() {
		guard isCurrent, let owner = libraryNavigationOwner else { return }
		if titleOwner !== owner {
			removeTitle()
			titleOwner = owner
		}
		if owner.navigationItem.titleView !== principal { owner.navigationItem.titleView = principal }
		trailing.update(more, from: self)
	}

	private func removeTitle() {
		if titleOwner?.navigationItem.titleView === principal { titleOwner?.navigationItem.titleView = nil }
		titleOwner = nil
	}

	private func openProfile(_ mid: Int) {
		guard isCurrent, mid > 0 else { return }
		UserSpaceSeedCache.seedProfile(mid: mid, name: model.authorName, face: model.authorFace)
		environment.coordinator?.navigate(to: .userSpace(mid))
	}

	private struct MenuState: Equatable {
		let body: String?
		let mid: Int?
		let own: Bool
		let deleting: Bool
	}

	private func makeMenu(_ state: MenuState) -> UIMenu {
		var actions: [UIMenuElement] = []
		let copy: @MainActor (String) -> Void = { text in
			UIPasteboard.general.string = text
			AppNoticeCenter.shared.show(String(localized: "Copied"), style: .success)
		}
		if let url = MomentDetailViewModel.shareURL(for: dynamicId) {
			actions.append(UIAction(title: String(localized: "Share Link"), image: UIImage(systemName: ContentActionKind.share.symbol())) {
				[weak self] _ in self?.presentPrompt(UIActivityViewController(activityItems: [url], applicationActivities: nil))
			})
			actions.append(UIAction(title: String(localized: "Copy Dynamic Link"), image: UIImage(systemName: "link")) {
				_ in copy(url.absoluteString)
			})
		}
		if let text = state.body {
			actions.append(contentsOf: TextCopyMenu.actions(
				text: text,
				presenter: { [weak self] in self },
				onCopyAll: copy
			))
		}
		if let mid = state.mid, mid > 0 {
			let profile = UIAction(title: String(localized: "UP Space"), image: UIImage(systemName: "person.crop.circle")) {
				[weak self] _ in self?.openProfile(mid)
			}
			actions.append(UIMenu(options: .displayInline, children: [profile]))
		}
		if state.own {
			let delete = UIAction(title: String(localized: "Delete Moment"), image: UIImage(systemName: "trash"),
								  attributes: state.deleting ? [.destructive, .disabled] : .destructive) {
				[weak self] _ in self?.confirmDeletion()
			}
			actions.append(UIMenu(options: .displayInline, children: [delete]))
		}
		return UIMenu(children: actions)
	}

	private func presentPrompt(_ controller: UIViewController) {
		guard isCurrent, viewIfLoaded?.window != nil, presentedViewController == nil,
			  libraryNavigationOwner?.presentedViewController == nil else { return }
		controller.popoverPresentationController?.barButtonItem = more
		prompt = controller
		present(controller, animated: true)
	}

	private func confirmDeletion() {
		guard account.isCurrent, model.isOwnMoment, deletion == nil else { return }
		let alert = UIAlertController(title: String(localized: "Delete this moment?"),
									  message: String(localized: "This action cannot be undone."), preferredStyle: .actionSheet)
		alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
		alert.addAction(UIAlertAction(title: String(localized: "Delete Moment"), style: .destructive) { [weak self] _ in
			guard let self, self.isCurrent, self.model.isOwnMoment, self.deletion == nil else { return }
			self.deletion = Task { [weak self, model = self.model, account = self.account] in
				guard !Task.isCancelled, account.isCurrent else { return }
				let deleted = await model.deleteMoment()
				guard let self, self.isCurrent, !Task.isCancelled else { return }
				self.deletion = nil
				if deleted { self.onDismiss?() } else { self.render() }
			}
			self.render()
		})
		presentPrompt(alert)
	}

	private func removeContent() {
		single?.tearDown()
		split?.tearDown()
		for child in children {
			child.willMove(toParent: nil)
			child.view.removeFromSuperview()
			child.removeFromParent()
		}
		single = nil
		split = nil
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {}

	func tearDown() { teardown() }

	func teardown() {
		stopped = true
		renderBinder.stop()
		detailLinks.deactivate()
		environment.coordinator?.contentLinks.cancel(lifetimeID: detailLinks.id)
		loadTask?.cancel()
		deletion?.cancel()
		prompt?.dismiss(animated: false)
		preview.dismiss()
		sheet.dismiss(animated: false)
		trailing.update(nil, from: self)
		removeTitle()
		removeContent()
		onDismiss = nil
	}
}

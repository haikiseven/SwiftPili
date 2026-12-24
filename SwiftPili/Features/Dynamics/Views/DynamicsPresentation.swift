import Observation
import UIKit

@MainActor
final class DynamicsPreview {
	private let owner = UUID()
	private weak var overlay: ImagePreviewOverlayCoordinator?

	func show(_ item: ImagePreviewItem, from page: UIViewController) {
		guard let window = page.viewIfLoaded?.window, let scene = window.windowScene else { return }
		let next = ImagePreviewOverlayCoordinator.shared(for: scene)
		if overlay !== next { dismiss() }
		overlay = next
		next.present(item: item, ownerID: owner, sourceWindow: window, clearBinding: { _ in })
	}

	func dismiss() {
		overlay?.dismiss(ownerID: owner, animated: false)
		overlay = nil
	}
}

extension PageNavigationSheet {
	func showRepost(_ item: DynamicFeedResult.DynamicItem, from page: UIViewController,
					account: DynamicsPageAccount, post: @escaping RepostPageController.Post) {
		guard account.isCurrent else { return }
		let editor = RepostPageController()
		editor.update(quote: RepostPageQuote(item), canPost: { account.isCurrent }, onRepost: { text in
			guard account.isCurrent, !Task.isCancelled else { return false }
			return await post(text)
		}, onClose: { [weak self] in self?.dismiss() })
		editor.view.backgroundColor = .systemBackground
		let short = UISheetPresentationController.Detent.custom { min(320, $0.maximumDetentValue) }
		present(editor, from: page, detents: [short, .medium()]) { editor.stop() }
	}
}

// Only items without a routable post ID need this sheet. The reply stack owns its own navigation bar.
@MainActor
final class DynamicsCommentPresentation: NSObject, UIAdaptivePresentationControllerDelegate {
	private let page = CommentReplyNavigationController()
	private let state: DynamicCommentPageState
	private let author: Int?
	private let links = ContentLinkLifetime()
	private let threadLinks = ContentLinkLifetime()
	private let preview = DynamicsPreview()
	private let account = DynamicsPageAccount.capture()
	private let notice = NativeToastView(effect: nil)
	private let loading = UIButton(type: .system)
	private let undo = UIButton(type: .system)
	private var environment = CommentFeedEnvironment()
	private var parentLink: ContentLinkContext?
	private var reducesMotion = false
	private var defersLinks = false
	private let binder = ObservationBinder<CommentReplyContent?>()
	private var onClose: (() -> Void)?

	init(_ item: DynamicFeedResult.DynamicItem) {
		state = DynamicCommentPageState(session: DynamicCommentSession(source: DynamicCommentPageState.source(for: item)))
		author = item.modules?.moduleAuthor?.mid
	}

	func present(from host: UIViewController, environment: CommentFeedEnvironment, parentLink: ContentLinkContext?,
				 reducesMotion: Bool, defersLinks: Bool, onClose: @escaping () -> Void) -> Bool {
		guard account == .capture(), host.viewIfLoaded?.window != nil, host.presentedViewController == nil,
			  host.libraryNavigationOwner?.presentedViewController == nil else { return false }
		self.onClose = onClose
		page.modalPresentationStyle = .pageSheet
		page.sheetPresentationController?.prefersGrabberVisible = true
		page.presentationController?.delegate = self
		page.view.backgroundColor = .systemBackground
		page.view.tintColor = .biliAccent
		update(environment, parentLink: parentLink, reducesMotion: reducesMotion, defersLinks: defersLinks)
		let feedback = UIStackView(arrangedSubviews: [notice, loading, undo])
		feedback.axis = .vertical
		feedback.spacing = AppSpacing.s
		feedback.alignment = .center
		feedback.translatesAutoresizingMaskIntoConstraints = false
		page.view.addSubview(feedback)
		NSLayoutConstraint.activate([
			feedback.centerXAnchor.constraint(equalTo: page.view.centerXAnchor),
			feedback.widthAnchor.constraint(lessThanOrEqualTo: page.view.widthAnchor, constant: -32),
			feedback.bottomAnchor.constraint(equalTo: page.view.keyboardLayoutGuide.topAnchor, constant: -64),
		])
		undo.addAction(UIAction { _ in ContentFilterUndoToastCenter.shared.performUndo() }, for: .touchUpInside)
		loading.setTitle(String(localized: "Opening Link"), for: .normal)
		loading.setImage(UIImage(systemName: "xmark.circle"), for: .normal)
		loading.accessibilityLabel = String(localized: "Cancel")
		loading.addAction(UIAction { [weak self] _ in
			guard let self else { return }
			self.environment.coordinator?.contentLinks.cancel(lifetimeID: self.links.id)
		}, for: .touchUpInside)
		host.present(page, animated: true)
		return true
	}

	func update(_ environment: CommentFeedEnvironment, parentLink: ContentLinkContext?, reducesMotion: Bool, defersLinks: Bool) {
		self.environment = environment
		self.parentLink = parentLink
		self.reducesMotion = reducesMotion
		self.defersLinks = defersLinks
		render()
	}

	private func render() {
		guard onClose != nil, account == .capture(), environment.coordinator != nil else { return }
		if binder.isActive {
			binder.invalidate(forceApply: true)
			return
		}
		binder.start(derive: { [weak self] in
			guard let self, self.onClose != nil, self.account == .capture(),
				  let app = self.environment.coordinator else { return nil }
			let actions = DynamicCommentPageState.Actions(
				close: { [weak self] in self?.close() },
				openProfile: { [weak self] mid in
					guard let self, self.account == .capture() else { return }
					self.close { app.navigate(to: .userSpace(mid)) }
				},
				preview: { [weak self] item in
					guard let self else { return }
					self.preview.show(item, from: self.page)
				},
				cancelLinks: { app.contentLinks.cancel() }
			)
			let content = self.state.content(upMid: self.author, animated: !self.reducesMotion, actions: actions)
			_ = app.contentLinks.presentation
			_ = AppNoticeCenter.shared.message
			_ = AppNoticeCenter.shared.alert
			if content.destination != nil {
				_ = ContentFilterUndoToastCenter.shared.currentToast
			}
			return content
		}, apply: { [weak self] content, _ in
			guard let self, let content, let app = self.environment.coordinator else { return }
			self.feedback(app.contentLinks, inThread: content.destination != nil)
			let scope = self.links.capture().guarded { [account = self.account] in account == .capture() }
				.preparingNavigation { [weak self] in self?.close() }
			let origin = self.parentLink?.joining(scope, presentsFeedback: true) ?? scope
			self.page.apply(.init(content: content, reducesMotion: self.reducesMotion, environment: self.environment,
								  parentLink: origin, defersLinks: self.defersLinks, threadLinks: self.threadLinks))
		})
	}

	private func feedback(_ controller: ContentLinkController, inThread: Bool) {
		let notices = AppNoticeCenter.shared
		notice.isHidden = notices.message == nil
		notice.configure(notices.message)
		let toast = inThread ? ContentFilterUndoToastCenter.shared.currentToast : nil
		undo.isHidden = toast == nil
		if let toast {
			var config = UIButton.Configuration.filled()
			config.title = "\(toast.message)  \(toast.undoLabel)"
			config.image = UIImage(systemName: toast.systemImage)
			config.imagePadding = 8
			config.cornerStyle = .capsule
			undo.configuration = config
		}
		loading.isHidden = true
		guard let link = controller.presentation, link.scopeID == links.id || link.scopeID == threadLinks.id else {
			if let error = notices.alert, page.presentedViewController == nil, page.view.window != nil {
				let alert = UIAlertController(title: String(localized: "Operation Failed"), message: error.text, preferredStyle: .alert)
				alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { _ in notices.dismissAlert(id: error.id) })
				page.present(alert, animated: true)
			}
			return
		}
		guard page.presentedViewController == nil else { return }
		let alert: UIAlertController
		switch link.status {
		case .loading:
			loading.isHidden = false
			return
		case .failed(let reason):
			alert = UIAlertController(title: String(localized: "Unable to Open Link"), message: reason, preferredStyle: .alert)
			alert.addAction(UIAlertAction(title: String(localized: "Retry"), style: .default) { _ in controller.retry(link.id) })
		case .unsupported:
			alert = UIAlertController(title: String(localized: "Link Unavailable"),
									  message: String(localized: "This link cannot be opened in SwiftPili."), preferredStyle: .alert)
		}
		if BiliLinkHostPolicy.isSupportedScheme(link.pageURL.scheme) {
			alert.addAction(UIAlertAction(title: String(localized: "Open Original Page"), style: .default) { _ in controller.openPage(link.id) })
		}
		alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in controller.cancel(requestID: link.id) })
		page.present(alert, animated: true)
	}

	func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { close(animated: false) }

	func close(animated: Bool = true, completion: (@MainActor () -> Void)? = nil) {
		guard let onClose else {
			completion?()
			return
		}
		self.onClose = nil
		binder.stop()
		preview.dismiss()
		links.deactivate()
		environment.coordinator?.contentLinks.cancel(lifetimeID: links.id)
		page.retire()
		let presenter = page.presentingViewController
		onClose()
		if let presenter, presenter.presentedViewController === page {
			presenter.dismiss(animated: animated, completion: completion)
		} else {
			completion?()
		}
	}
}

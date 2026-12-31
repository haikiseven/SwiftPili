import Observation
import PhotosUI
import UIKit

enum ChatPageFeedback: Equatable {
	case signedOut, loading, empty, content
	case initialFailure(String?)
	case historyFailure(String)

	init(authenticated: Bool, hasRows: Bool, loaded: Bool, attempted: Bool,
		 reading: Bool, initialFailure: String?, historyFailure: String?) {
		if !authenticated {
			self = .signedOut
		} else if hasRows {
			// Populated conversations keep history retries in the table header.
			self = .content
		} else if !loaded {
			self = reading || !attempted ? .loading : .initialFailure(initialFailure)
		} else if let historyFailure {
			self = .historyFailure(historyFailure)
		} else {
			self = .empty
		}
	}
}

@MainActor
final class ChatPageController: UIViewController, UIKitCollectionControllable {
	private let model: ChatViewModel
	private let coordinator: AppCoordinator
	let list = ChatTableViewController()
	let composer = ChatComposerView()
	private let keyboardFrame: @MainActor (UIView) -> CGRect
	private var composerBottom: NSLayoutConstraint?
	private var requiredBottomInset: CGFloat = 0
	private let placeholder = UIContentUnavailableView(configuration: UIContentUnavailableConfiguration.empty())
	private(set) var feedback: ChatPageFeedback?
	private var face: String?
	private let trailing = PageTrailingButton()
	private var profileItem: UIBarButtonItem?
	private var linkContext: ContentLinkContext?
	private var animateScroll = false
	private var visible = false
	private var active = false
	private let activity = MessageSceneActivity()
	private var retired = false
	private var visibleRun: Task<Void, Never>?
	private var picker: CommentPhotoPickerSession?
	private let previewOwner = UUID()
	private weak var preview: ImagePreviewOverlayCoordinator?
	private weak var errorAlert: UIAlertController?

	init(model: ChatViewModel, coordinator: AppCoordinator,
		 keyboardFrame: @escaping @MainActor (UIView) -> CGRect = { $0.keyboardLayoutGuide.layoutFrame }) {
		self.model = model
		self.coordinator = coordinator
		self.keyboardFrame = keyboardFrame
		super.init(nibName: nil, bundle: nil)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		activity.onChange = { [weak self] in self?.syncRun() }
		view.addSubview(activity)
		view.backgroundColor = .systemBackground
		addChild(list)
		guard let history = list.view else { return }
		for child in [history, placeholder, composer] {
			child.translatesAutoresizingMaskIntoConstraints = false
			view.addSubview(child)
		}
		list.didMove(toParent: self)

		let safe = view.safeAreaLayoutGuide
		let keyboard = view.keyboardLayoutGuide
		keyboard.followsUndockedKeyboard = traitCollection.userInterfaceIdiom == .pad
		let bottom = composer.bottomAnchor.constraint(
			equalTo: keyboard.followsUndockedKeyboard ? safe.bottomAnchor : keyboard.topAnchor,
			constant: -UnifiedComposerMetrics.restingBottomPadding)
		if keyboard.followsUndockedKeyboard { composerBottom = bottom }
		let fill = composer.widthAnchor.constraint(equalTo: safe.widthAnchor, constant: -2 * AppSpacing.l)
		fill.priority = .defaultHigh
		NSLayoutConstraint.activate([
			history.topAnchor.constraint(equalTo: view.topAnchor),
			history.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
			history.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
			history.bottomAnchor.constraint(equalTo: composer.topAnchor, constant: -6),
			placeholder.topAnchor.constraint(equalTo: history.safeAreaLayoutGuide.topAnchor),
			placeholder.bottomAnchor.constraint(equalTo: history.bottomAnchor),
			placeholder.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
			placeholder.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
			composer.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
			composer.widthAnchor.constraint(lessThanOrEqualToConstant: ReadableWidth.feed - 2 * AppSpacing.l),
			fill,
			bottom,
		])

		composer.sendMessage = model.sendMessage
		composer.sendImage = model.sendImage
		composer.onPick = { [weak self] limit in self?.pickPhotos(limit: limit) }
		composer.onFailure = { [weak self] message in self?.showError(message) }
		registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: ChatPageController, _) in
			self.render()
		}
		observe()
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		guard let composerBottom else { return }
		let lift = IPadKeyboardComposerLayout.bottomLift(keyboard: keyboardFrame(view),
			safeBounds: view.safeAreaLayoutGuide.layoutFrame, composer: composer.frame)
		let target = -UnifiedComposerMetrics.restingBottomPadding - lift
		if abs(composerBottom.constant - target) > 0.5 { composerBottom.constant = target }
	}

	func configure(face: String?, navigationName: String? = nil, linkContext: ContentLinkContext?,
				   animateScroll: Bool, reduceTransparency: Bool) {
		guard !retired else { return }
		self.face = face
		if let navigationName {
			let button = profileItem?.customView as? NavigationProfileButton ?? NavigationProfileButton(.chat)
			if profileItem == nil { profileItem = UIBarButtonItem(customView: button) }
			let title = String(format: String(localized: "Open %@'s profile"), navigationName)
			button.configure(title: title, url: face) { [weak self] in
				guard let self, self.visible, !self.retired, self.linkContext?.isCurrent() != false else { return }
				self.coordinator.navigate(to: .userSpace(self.model.talkerId))
			}
		} else {
			(profileItem?.customView as? NavigationProfileButton)?.reset()
			profileItem = nil
		}
		if visible { trailing.update(profileItem, from: self) }
		self.linkContext = linkContext
		self.animateScroll = animateScroll
		composer.applySurface(reduceTransparency: reduceTransparency)
		if isViewLoaded { render() }
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		guard !retired else { return }
		active = environment.isActive && environment.isTabSelected
		requiredBottomInset = environment.bottomSafeAreaInset
		if isViewLoaded {
			syncBottomInset()
			syncRun()
		}
	}

	override func viewSafeAreaInsetsDidChange() {
		super.viewSafeAreaInsetsDidChange()
		syncBottomInset()
	}

	private func syncBottomInset() {
		// The host can configure a chat before containment supplies its native safe area.
		guard isViewLoaded, !retired else { return }
		let extra = CollectionBottomInset.additional(required: requiredBottomInset,
			safeArea: view.safeAreaInsets.bottom, applied: additionalSafeAreaInsets.bottom)
		if abs(extra - additionalSafeAreaInsets.bottom) > 0.5 {
			additionalSafeAreaInsets.bottom = extra
		}
	}

	private var observeGeneration: UInt64 = 0

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		visible = true
		trailing.update(profileItem, from: self)
		syncRun()
		if !retired { observe() }
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		if !retired { trailing.update(profileItem, from: self) }
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		visible = false
		observeGeneration &+= 1
		syncRun()
	}

	private func syncRun() {
		if visible && active && activity.active && !retired && model.isAuthenticated {
			if visibleRun == nil { visibleRun = Task { [model] in await model.runWhileVisible() } }
		} else if let run = visibleRun {
			run.cancel()
			visibleRun = nil
			model.stopVisibleRun()
		}
	}

	func tearDown() {
		guard !retired else { return }
		retired = true
		activity.stop()
		trailing.update(nil, from: self)
		(profileItem?.customView as? NavigationProfileButton)?.reset()
		profileItem = nil
		syncRun()
		clearPrivateContent()
		linkContext = nil
		if isViewLoaded { render() }
	}

	private func clearPrivateContent() {
		picker?.cancel()
		picker = nil
		preview?.dismiss(ownerID: previewOwner, animated: false)
		preview = nil
		errorAlert?.dismiss(animated: false)
		composer.reset()
	}

	private func observe() {
		guard !retired else { return }
		observeGeneration &+= 1
		let generation = observeGeneration
		withObservationTracking {
			render()
		} onChange: { [weak self] in
			Task { @MainActor in
				guard let self, !self.retired, self.observeGeneration == generation else { return }
				self.observe()
			}
		}
	}

	private var authenticated: Bool { !retired && model.isAuthenticated }
	var draftIdentity: (source: ChatAccountSource, id: Int)? {
		authenticated ? (model.source, model.talkerId) : nil
	}

	private func render() {
		let signedIn = authenticated
		if !signedIn && !retired && feedback != .signedOut {
			syncRun()
			clearPrivateContent()
		}
		composer.isAuthenticated = signedIn
		let regular = traitCollection.horizontalSizeClass == .regular
		let width = view.bounds.width > 0 ? view.bounds.width : WindowMetricsFallback.currentWidth
		let bubbleMax: CGFloat = regular ? 360 : min(280, max(220, floor(width * 0.72)))
		let rows = signedIn ? model.displayRows : []
		list.update(
			rows: rows, rowsRevision: signedIn ? model.rowsRevision : nil, rowsSeries: signedIn ? model.rowsSeries : nil,
			talkerID: model.talkerId, face: face, myUID: signedIn ? model.myUID : nil,
			bubbleMaxWidth: bubbleMax, isRegularWidth: regular,
			hasMore: signedIn && model.hasMore, isLoadingOlder: signedIn && model.isLoadingOlder,
			isReading: signedIn && model.isReading, loadedOnce: signedIn && model.loadedOnce,
			historyFailure: signedIn ? model.historyFailure : nil,
			scrollTargetID: signedIn ? model.scrollTargetID : nil, animateScroll: animateScroll,
			onLoadOlder: model.loadOlder, onRetryHistory: model.retryHistory,
			onOpenUser: { [weak self] uid in
				guard let self, authenticated else { return }
				coordinator.navigate(to: .userSpace(uid))
			},
			onOpenURL: { [weak self] url in
				guard let self, authenticated else { return }
				let context = linkContext?.guarded { [weak self] in self?.authenticated == true }
				coordinator.handle(url: url, context: context)
			},
			onPreviewImage: { [weak self] url in self?.showImage(url) },
			onRecall: { [weak self] message in
				Task { @MainActor in await self?.model.recallMessage(message) }
			}
		)
		let next = ChatPageFeedback(authenticated: signedIn, hasRows: !rows.isEmpty,
									loaded: model.loadedOnce, attempted: model.initialAttempted,
									reading: model.isReading, initialFailure: model.initialFailure,
									historyFailure: model.historyFailure)
		guard feedback != next else { return }
		feedback = next
		placeholder.isHidden = next == .content
		var config = UIContentUnavailableConfiguration.empty()
		switch next {
		case .content: return
		case .loading: config = .loading()
		case .empty:
			config.image = UIImage(systemName: "bubble.left.and.bubble.right")
			config.text = String(localized: "No messages yet")
			config.secondaryText = String(localized: "Say hi to start the conversation.")
		case .signedOut:
			config.image = UIImage(systemName: "person.crop.circle.badge.exclamationmark")
			config.text = String(localized: "Sign In Required")
		case .initialFailure, .historyFailure:
			config.image = UIImage(systemName: "exclamationmark.triangle")
			config.text = String(localized: "Load Failed")
			config.secondaryText = model.loadedOnce ? model.historyFailure : model.initialFailure
			config.button = .filled()
			config.button.title = String(localized: "Retry")
			config.buttonProperties.primaryAction = UIAction { [weak self] _ in
				guard let self, authenticated, feedback == next else { return }
				if case .initialFailure = next { model.retryInitial() } else { model.retryHistory() }
			}
		}
		config.background = .clear()
		placeholder.configuration = config
	}

	private func pickPhotos(limit: Int) {
		guard authenticated, limit > 0, presentedViewController == nil else { return }
		let session = CommentPhotoPickerSession(selectionLimit: limit)
		picker = session
		session.present(from: self) { [weak self, weak session] results in
			guard let self, let session, picker === session, authenticated else { return }
			picker = nil
			composer.stage(results.map { CommentUploadImage.SendableProvider($0.itemProvider) })
		}
	}

	private func showImage(_ url: URL) {
		guard authenticated, let window = view.window, let scene = window.windowScene else { return }
		let overlay = ImagePreviewOverlayCoordinator.shared(for: scene)
		preview = overlay
		overlay.present(item: ImagePreviewItem(urls: [url], index: 0), ownerID: previewOwner,
						sourceWindow: window, clearBinding: { _ in })
	}

	private func showError(_ message: String) {
		guard authenticated, visible, presentedViewController == nil else { return }
		let alert = UIAlertController(title: String(localized: "Send failed"), message: message, preferredStyle: .alert)
		alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel))
		errorAlert = alert
		present(alert, animated: true)
	}
}

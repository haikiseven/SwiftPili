import Observation
import UIKit

enum LibraryToolbar {
	case history(paused: Bool, updating: Bool, canClear: Bool, toggle: () -> Void, clear: () -> Void)
	case watchLater(canPlay: Bool, canManage: Bool, hasWatched: Bool,
					play: () -> Void, removeWatched: () -> Void, clear: () -> Void)
}

@MainActor
final class LibraryPageController: UIViewController, UIKitCollectionControllable, UISearchBarDelegate {
	private let feed = MineLibraryRowFeedController()
	private let feedback = LibraryPageFeedbackView()
	private let stack = UIStackView()
	private var historyBar: LibraryPageHistoryBar?
	private weak var owner: UIViewController?
	private lazy var navigationSearch = LibraryNavigationSearch()
	private var search: UISearchController { navigationSearch.controller }
	private enum ToolbarSignature: Equatable {
		case history(paused: Bool, updating: Bool, canClear: Bool)
		case watchLater(canPlay: Bool, canManage: Bool, hasWatched: Bool)
	}

	private let primary = UIBarButtonItem()
	private let secondary = UIBarButtonItem()
	private var lastToolbarSignature: ToolbarSignature?
	private var onPrimaryAction: (() -> Void)?
	private var onClearAction: (() -> Void)?
	private var onRemoveWatchedAction: (() -> Void)?
	private var onSearch: ((String) -> Void)?
	private var toast: NativeToastView?
	private var toastBottom: NSLayoutConstraint?
	private var actionError: String?
	private var clearError: (() -> Void)?
	private weak var errorAlert: UIAlertController?
	private let tasks = LibraryPageTasks()
	private let binder = ObservationBinder<LibraryPage?>()
	private var hostEnvironment = UIKitHostEnvironment()
	private var covered = false
	private var canObserve: Bool { source != nil && !covered && hostEnvironment.isActive && hostEnvironment.isTabSelected }
	private var source: (any LibraryPageSource)?

	init(source: (any LibraryPageSource)? = nil, search: LibraryNavigationSearch? = nil) {
		self.source = source
		super.init(nibName: nil, bundle: nil)
		if let search { navigationSearch = search }
	}

	func zoomSource(for id: MineRowID) -> RouteZoomSource {
		feed.registerZoomSource(for: id)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .systemBackground
		stack.axis = .vertical
		stack.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(stack)
		addChild(feed)
		stack.addArrangedSubview(feed.view)
		feed.didMove(toParent: self)
		setContentScrollView(feed.collectionView, for: .bottom)
		feedback.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(feedback)
		let safe = feed.view.safeAreaLayoutGuide
		NSLayoutConstraint.activate([
			stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
			stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
			stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
			stack.bottomAnchor.constraint(equalTo: view.bottomAnchor),
			feedback.topAnchor.constraint(equalTo: safe.topAnchor),
			feedback.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
			feedback.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
			feedback.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
		])
		syncObservation()
	}

	private func syncObservation() {
		guard source != nil else { binder.stop(); return }
		if !binder.isActive {
			binder.start(initiallySuspended: !canObserve, derive: { [weak self] in
				_ = CoverPresentationStore.shared.presentation
				_ = AccentStore.shared.semanticAccent
				return self?.source?.page
			}, apply: { [weak self] page, previous in
				guard let self, let page else { return }
				page.apply(to: self)
				self.tasks.updateNotice(page.notice?.id) { [weak self] id in
					self?.source?.clearNotice(id)
				}
				if previous != nil { self.didFinishHostUpdate() }
			})
		} else if canObserve {
			binder.resume(forceApply: true)
		} else {
			binder.suspend()
		}
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		hostEnvironment = environment
		loadViewIfNeeded()
		syncObservation()
		toastBottom?.constant = -(16 + environment.bottomSafeAreaInset)
		var feedEnvironment = environment
		if let source {
			feedEnvironment.onRefresh = {
				await source.refresh()
				return false
			}
		}
		feed.applyHostEnvironment(feedEnvironment)
		feedback.keyboardDismissMode = environment.keyboardDismissMode
	}

	override func didMove(toParent parent: UIViewController?) {
		super.didMove(toParent: parent)
		// Joining the host happens before the push, so the search row is there on the first frame.
		if parent != nil { installNavigation() }
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		installNavigation()
		binder.defersChanges = animated && transitionCoordinator != nil
		// An interactive return can expose this view without ever completing.
		if !covered { startLoading() }
	}

	private func startLoading() {
		guard source != nil else { return }
		tasks.appear { [weak self] in await self?.source?.loadOnAppearance() }
	}

	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
		binder.defersChanges = animated && transitionCoordinator != nil
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		defer { binder.defersChanges = false }
		if presentedViewController == nil {
			covered = true
			syncObservation()
			tasks.disappear()
		}
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		binder.defersChanges = false
		if covered {
			covered = false
			syncObservation()
			startLoading()
		}
		installNavigation()
		presentErrorIfNeeded()
	}

	// The embedded favorites results use only update(config:...), never this page's navigation.
	func configurePage(
		title: String, query: String, onSearch: @escaping (String) -> Void, toolbar: LibraryToolbar,
		notice: ToastMessage?, error: String?, clearError: @escaping () -> Void
	) {
		loadViewIfNeeded()
		if self.title != title { self.title = title }
		if self.onSearch == nil {
			search.searchBar.delegate = self
			search.searchBar.text = query
			search.obscuresBackgroundDuringPresentation = false
			search.hidesNavigationBarDuringPresentation = false
		}
		self.onSearch = onSearch
		let signature: ToolbarSignature
		switch toolbar {
		case let .history(paused, updating, canClear, toggle, clear):
			onPrimaryAction = toggle
			onClearAction = clear
			onRemoveWatchedAction = nil
			signature = .history(paused: paused, updating: updating, canClear: canClear)
			if lastToolbarSignature != signature {
				lastToolbarSignature = signature
				search.searchBar.placeholder = String(localized: "Search history")
				primary.primaryAction = UIAction(image: UIImage(systemName: paused ? "eye.slash.fill" : "eye.slash")) {
					[weak self] _ in self?.onPrimaryAction?()
				}
				primary.tintColor = paused ? .biliAccent : .label
				primary.accessibilityLabel = paused ? String(localized: "Resume Watch History") : String(localized: "Pause Watch History")
				primary.isEnabled = !updating
				secondary.primaryAction = nil
				secondary.image = UIImage(systemName: NavigationButtonStyle.more)
				secondary.accessibilityLabel = NavigationButtonStyle.moreLabel
				secondary.isEnabled = true
				secondary.menu = UIMenu(children: [
					UIAction(title: String(localized: "Watch Statistics"), image: UIImage(systemName: "chart.bar.xaxis")) {
						[weak self] _ in self?.openWatchStatistics()
					},
					UIAction(title: String(localized: "Clear History"), image: UIImage(systemName: "trash"),
							 attributes: canClear ? .destructive : [.destructive, .disabled]) { [weak self] _ in
						self?.confirm(title: String(localized: "Clear all watch history?"),
									  action: String(localized: "Clear History")) { [weak self] in
							self?.onClearAction?()
						}
					},
				])
			}
		case let .watchLater(canPlay, canManage, hasWatched, play, removeWatched, clear):
			onPrimaryAction = play
			onRemoveWatchedAction = removeWatched
			onClearAction = clear
			signature = .watchLater(canPlay: canPlay, canManage: canManage, hasWatched: hasWatched)
			if lastToolbarSignature != signature {
				let previous = lastToolbarSignature
				lastToolbarSignature = signature
				let oldWatched: Bool?
				if case .watchLater(_, _, let watched) = previous {
					oldWatched = watched
				} else {
					oldWatched = nil
					search.searchBar.placeholder = String(localized: "Search Watch Later")
					primary.primaryAction = UIAction(image: UIImage(systemName: "play.fill")) {
						[weak self] _ in self?.onPrimaryAction?()
					}
					primary.accessibilityIdentifier = "watchLater.playAll"
					primary.accessibilityLabel = String(localized: "Play All")
					secondary.image = UIImage(systemName: NavigationButtonStyle.more)
					secondary.accessibilityLabel = NavigationButtonStyle.moreLabel
				}
				primary.isEnabled = canPlay
				secondary.isEnabled = canManage
				if oldWatched == hasWatched { break }
				secondary.menu = UIMenu(children: [
					UIAction(title: String(localized: "Remove Watched"), image: UIImage(systemName: "checkmark.circle"),
							 attributes: hasWatched ? [] : .disabled) { [weak self] action in
						self?.confirm(title: String(localized: "Remove all watched videos from Watch Later?"),
									  action: action.title) { [weak self] in
							self?.onRemoveWatchedAction?()
						}
					},
					UIAction(title: String(localized: "Clear All"), image: UIImage(systemName: "trash"),
							 attributes: .destructive) { [weak self] action in
						self?.confirm(title: String(localized: "Clear the entire Watch Later list?"),
									  action: action.title) { [weak self] in
							self?.onClearAction?()
						}
					},
				])
			}
		}
		installNavigation()
		configureFeedback(notice: notice, error: error, clearError: clearError)
	}

	func configureFeedback(notice: ToastMessage?, error: String?, clearError: @escaping () -> Void) {
		if notice != nil, toast == nil {
			let banner = NativeToastView()
			toastBottom = banner.mountLibraryNotice(in: view, safe: feed.view.safeAreaLayoutGuide,
												  inset: hostEnvironment.bottomSafeAreaInset)
			toast = banner
		}
		toast?.configure(notice)
		toast?.isHidden = notice == nil
		actionError = error
		self.clearError = clearError
		presentErrorIfNeeded()
	}

	private func openWatchStatistics() {
		guard let nav = owner?.navigationController ?? navigationController, nav.transitionCoordinator == nil,
			  !(nav.topViewController is WatchStatsPageController) else { return }
		nav.pushViewController(WatchStatsPageController(), animated: true)
	}

	private func installNavigation() {
		guard onSearch != nil, let candidate = libraryChromeOwner else { return }
		if candidate !== owner { removeNavigation() }
		owner = candidate
		let item = candidate.navigationItem
		if item.title != title { item.title = title }
		if item.largeTitleDisplayMode != .never { item.largeTitleDisplayMode = .never }
		navigationSearch.install(on: candidate)
		if item.rightBarButtonItems != [secondary, primary] { item.rightBarButtonItems = [secondary, primary] }
	}

	private func removeNavigation() {
		guard let item = owner?.navigationItem else { return }
		navigationSearch.remove()
		item.rightBarButtonItems?.removeAll { $0 === primary || $0 === secondary }
		owner = nil
	}

	func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) { onSearch?(searchText) }
	func searchBarCancelButtonClicked(_ searchBar: UISearchBar) { onSearch?("") }

	func confirm(title: String, action: String, source: UIView? = nil, perform: @escaping () -> Void) {
		let alert = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
		alert.addAction(UIAlertAction(title: action, style: .destructive) { _ in perform() })
		alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
		if let source, source.window != nil {
			alert.popoverPresentationController?.sourceView = source
			alert.popoverPresentationController?.sourceRect = source.bounds
		} else {
			alert.popoverPresentationController?.barButtonItem = secondary
		}
		present(alert, animated: true)
	}

	private func presentErrorIfNeeded() {
		guard let actionError, errorAlert == nil, view.window != nil, presentedViewController == nil,
			  let owner = libraryNavigationOwner, owner.navigationController?.topViewController === owner else { return }
		let alert = UIAlertController(title: String(localized: "Operation Failed"), message: actionError, preferredStyle: .alert)
		alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { [weak self] _ in
			self?.clearError?()
		})
		errorAlert = alert
		present(alert, animated: true)
	}

	func update(
		config: MineLibrarySectionedFeedConfig, state: LibraryPageState,
		history: LibraryPageHistoryHeader?, accent: UIColor
	) {
		loadViewIfNeeded()
		if let history {
			let bar = historyBar ?? LibraryPageHistoryBar()
			if historyBar == nil {
				stack.insertArrangedSubview(bar, at: 0)
				historyBar = bar
			}
			bar.configure(history, accent: accent)
		} else {
			historyBar?.removeFromSuperview()
			historyBar = nil
		}
		feed.updateSectioned(config)
		let action = state == .continueLoading ? history?.onContinue ?? config.onFooterAction : config.onFooterAction
		feedback.configure(state, accent: accent) { action?() }
	}

	func didFinishHostUpdate() { feed.didFinishHostUpdate() }

	func tearDown() {
		binder.stop()
		tasks.cancel()
		source = nil
		if onSearch != nil { search.searchBar.delegate = nil }
		lastToolbarSignature = nil
		onPrimaryAction = nil
		onClearAction = nil
		onRemoveWatchedAction = nil
		onSearch = nil
		clearError = nil
		removeNavigation()
		feed.tearDown()
		guard viewIfLoaded?.window != nil else { return }
		feed.willMove(toParent: nil)
		feed.view.removeFromSuperview()
		feed.removeFromParent()
		historyBar?.removeFromSuperview()
		historyBar = nil
		feedback.removeFromSuperview()
		stack.removeFromSuperview()
	}
}

@MainActor
final class LibraryPageFeedbackView: UIScrollView {
	private var state: LibraryPageState?
	private var content: UIContentUnavailableView?
	private var onAction: (() -> Void)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		scrollsToTop = false
		contentInsetAdjustmentBehavior = .never
		if #available(iOS 26.0, *) { topEdgeEffect.isHidden = true }
		keyboardDismissMode = .onDrag
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func configure(_ state: LibraryPageState, accent: UIColor, onAction: @escaping () -> Void) {
		tintColor = accent
		self.onAction = onAction
		guard self.state != state else { return }
		self.state = state
		content?.removeFromSuperview()
		content = nil
		guard let config = state.configuration(traits: traitCollection, onAction: { [weak self] in
			guard self?.state == state else { return }
			self?.onAction?()
		}) else {
			isHidden = true
			return
		}
		isHidden = false
		contentOffset = .zero
		let message = UIContentUnavailableView(configuration: config)
		content = message
		message.translatesAutoresizingMaskIntoConstraints = false
		addSubview(message)
		let guide = contentLayoutGuide
		NSLayoutConstraint.activate([
			message.topAnchor.constraint(equalTo: guide.topAnchor),
			message.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
			message.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
			message.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
			message.widthAnchor.constraint(equalTo: frameLayoutGuide.widthAnchor),
			message.heightAnchor.constraint(greaterThanOrEqualTo: frameLayoutGuide.heightAnchor),
		])
	}

	// Let the feed handle pull-to-refresh unless a button or an overflowing message needs the touch.
	override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
		let hit = super.hitTest(point, with: event)
		if contentSize.height > bounds.height + 0.5 { return hit }
		var target = hit
		while let view = target, view !== self {
			if view is UIControl { return hit }
			target = view.superview
		}
		return nil
	}
}


extension NativeToastView {
	func mountLibraryNotice(in host: UIView, safe: UILayoutGuide, inset: CGFloat) -> NSLayoutConstraint {
		translatesAutoresizingMaskIntoConstraints = false
		host.addSubview(self)
		let bottom = bottomAnchor.constraint(equalTo: host.safeAreaLayoutGuide.bottomAnchor, constant: -(16 + inset))
		NSLayoutConstraint.activate([
			centerXAnchor.constraint(equalTo: host.centerXAnchor),
			leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 16),
			trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -16),
			bottom,
		])
		return bottom
	}
}

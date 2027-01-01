import Observation
import UIKit

@MainActor
final class FavoriteDetailPageController: UIViewController, UIKitCollectionControllable, UISearchBarDelegate {
	typealias Media = FavoriteContentResult.FavoriteMedia
	private let model: FavoriteDetailViewModel
	private let coordinator: AppCoordinator
	private let page = LibraryPageController()
	private let partitions = FavoritePartitionBar()
	private let stack = UIStackView()
	private var selection: FavoriteSelectionBar?
	private let navigationSearch = LibraryNavigationSearch()
	private var search: UISearchController { navigationSearch.controller }
	private let more = UIBarButtonItem()
	private let sort = UIBarButtonItem()
	private let play = UIBarButtonItem()
	private let toggle = UIBarButtonItem()
	private let done = UIBarButtonItem()
	private weak var owner: UIViewController?
	private var previousTitle: String?
	private var previousTitleMode: UINavigationItem.LargeTitleDisplayMode = .automatic
	private var installedTitle: String?
	private var environment = UIKitHostEnvironment()
	private var bottom: NSLayoutConstraint?
	private struct CardKey: Equatable {
		let revision: UInt64
		let keyword: String?
		let owned: Bool
		let busy: Bool
		let selection: Set<String>?
	}
	private var lastCardKey: CardKey?
	private var cards: [MineLibraryCardItem] = []

	private struct MoreMenuKey: Equatable {
		let canUnsubscribe: Bool
		let ownsFolder: Bool
		let canSelect: Bool
		let canEdit: Bool
		let title: String
	}

	private var covered = false
	private var closed = false
	private var lastSortMenuOrder: FavoriteDetailViewModel.SortOrder?
	private var lastMoreMenuKey: MoreMenuKey?
	private var lastMoreMenuHasActions = false
	private var canObserve: Bool { !closed && !covered && environment.isActive && environment.isTabSelected }
	private let binder = ObservationBinder<Void>()
	private let tasks = LibraryPageTasks()
	var onDismiss: (() -> Void)?

	init(model: FavoriteDetailViewModel, coordinator: AppCoordinator) {
		self.model = model
		self.coordinator = coordinator
		super.init(nibName: nil, bundle: nil)
		model.onLibraryChange = { [weak coordinator] change in
			for list in coordinator?.favoriteLists.allObjects ?? [] {
				list.apply(change)
			}
		}
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .systemBackground
		addChild(page)
		stack.addArrangedSubview(partitions)
		stack.addArrangedSubview(page.view)
		stack.axis = .vertical
		stack.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(stack)
		page.didMove(toParent: self)
		setContentScrollView(page.contentScrollView(for: .bottom), for: .bottom)
		let bottom = stack.bottomAnchor.constraint(equalTo: view.bottomAnchor)
		self.bottom = bottom
		NSLayoutConstraint.activate([
			stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
			stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			stack.trailingAnchor.constraint(equalTo: view.trailingAnchor), bottom,
		])
		partitions.onSelect = { [weak self] tid in
			guard let self, model.activeActionID == nil else { return }
			model.selectPartition(tid)
		}
		search.obscuresBackgroundDuringPresentation = false
		search.hidesNavigationBarDuringPresentation = false
		search.searchBar.placeholder = String(localized: "Search in folder")
		search.searchBar.text = model.activeKeyword
		search.searchBar.delegate = self
		sort.image = UIImage(systemName: "arrow.up.arrow.down")
		sort.accessibilityLabel = String(localized: "Sort")
		more.image = UIImage(systemName: NavigationButtonStyle.more)
		more.accessibilityLabel = NavigationButtonStyle.moreLabel
		play.primaryAction = UIAction(image: UIImage(systemName: "play.fill")) { [weak self] _ in self?.playAll() }
		play.accessibilityIdentifier = "favoriteDetail.playAll"
		play.accessibilityLabel = String(localized: "Play All")
		toggle.primaryAction = UIAction { [weak self] _ in self?.model.toggleSelectAll() }
		done.primaryAction = UIAction(title: String(localized: "Done")) { [weak self] _ in self?.model.exitSelectionMode() }
		done.style = .done
		syncObservation()
	}

	override func didMove(toParent parent: UIViewController?) {
		super.didMove(toParent: parent)
		// Joining the host happens before the push, so the search row is there on the first frame.
		if parent != nil {
			installNavigation()
			bindBottomScrollView(page.contentScrollView(for: .bottom))
		}
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		installNavigation()
		guard !closed else { return }
		binder.defersChanges = animated && transitionCoordinator != nil
		// An interactive return can expose this view without ever completing.
		if !covered { tasks.appear(model.loadInitial) }
	}

	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
		binder.defersChanges = animated && transitionCoordinator != nil
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		guard !closed else { return }
		binder.defersChanges = false
		if covered {
			covered = false
			syncObservation()
			tasks.appear(model.loadInitial)
		}
		installNavigation()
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

	override func viewSafeAreaInsetsDidChange() {
		super.viewSafeAreaInsetsDidChange()
		updateInsets()
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		self.environment = environment
		self.environment.onRefresh = { [model] in
			if model.activeActionID == nil { await model.refresh() }
			return false
		}
		loadViewIfNeeded()
		syncObservation()
		updateInsets()
	}

	private func updateInsets() {
		guard !closed, bottom != nil else { return }
		var feedEnvironment = environment
		if selection != nil {
			bottom?.constant = -max(view.safeAreaInsets.bottom, environment.bottomSafeAreaInset)
			feedEnvironment.bottomSafeAreaInset = 0
		} else {
			bottom?.constant = 0
		}
		page.applyHostEnvironment(feedEnvironment)
	}

	func didFinishHostUpdate() { page.didFinishHostUpdate() }

	func tearDown() {
		closed = true
		binder.stop()
		tasks.cancel()
		onDismiss = nil
		search.searchBar.delegate = nil
		removeNavigation()
		page.tearDown()
		guard viewIfLoaded?.window != nil else { return }
		page.willMove(toParent: nil)
		page.view.removeFromSuperview()
		page.removeFromParent()
	}

	private func syncObservation() {
		guard !closed else { binder.stop(); return }
		if !binder.isActive {
			binder.start(initiallySuspended: !canObserve, derive: { [model] in
				_ = model.activeActionID
				_ = model.isCurrentAccount
				_ = model.isSelecting
				_ = model.selectedResourceKeys
				_ = model.partitions
				_ = model.selectedTid
				_ = model.notice
				_ = model.actionError
				_ = model.sortOrder
				_ = model.ownsFolder
				_ = model.canUnsubscribe
				_ = model.canEditFolder
				_ = model.displayTitle
				_ = model.isSeason
				_ = model.items
				_ = model.isLoading
				_ = model.hasAttempted
				_ = model.canRetryLoading
				_ = model.loadError
				_ = model.activeKeyword
				_ = model.hasLoaded
				_ = model.hasMore
				_ = model.publishedGeneration
				_ = CoverPresentationStore.shared.presentation
				_ = AccentStore.shared.semanticAccent
			}, apply: { [weak self] _, _ in
				self?.render()
			})
		} else if canObserve {
			binder.resume(forceApply: true)
		} else {
			binder.suspend()
		}
	}

	private func render() {
		guard !closed else { return }
		let items = model.displayedItems
		let busy = model.activeActionID != nil || !model.isCurrentAccount
		let selecting = model.isSelecting
		if selecting != (selection != nil) {
			if selecting {
				let bar = FavoriteSelectionBar()
				bar.onCommand = { [weak self] command, button in self?.perform(command, source: button) }
				stack.addArrangedSubview(bar)
				selection = bar
			} else {
				selection?.removeFromSuperview()
				selection = nil
			}
			updateInsets()
		}
		partitions.configure(model.partitions, selected: model.selectedTid, enabled: !busy)
		updateToolbar(items, busy: busy)
		updateRows(items, busy: busy)
		page.configureFeedback(notice: model.notice, error: model.actionError, clearError: model.clearActionError)
		tasks.updateNotice(model.notice?.id) { [model] id in
			if model.notice?.id == id { model.notice = nil }
		}
	}

	private func installNavigation() {
		guard !closed, let next = libraryChromeOwner else { return }
		if next !== owner { removeNavigation() }
		let item = next.navigationItem
		if owner !== next {
			previousTitle = item.title
			previousTitleMode = item.largeTitleDisplayMode
			owner = next
		}
		installedTitle = model.displayTitle
		if item.title != installedTitle { item.title = installedTitle }
		if item.largeTitleDisplayMode != .never { item.largeTitleDisplayMode = .never }
		navigationSearch.install(on: next)
		let buttons = model.isSelecting ? [done, toggle] : (model.isSeason ? [more, play] : [more, play, sort])
		if item.rightBarButtonItems != buttons { item.rightBarButtonItems = buttons }
	}

	private func removeNavigation() {
		defer { navigationSearch.remove() }
		guard let item = owner?.navigationItem else { return }
		if item.title == installedTitle && item.searchController === search {
			item.title = previousTitle
			if item.largeTitleDisplayMode == .never { item.largeTitleDisplayMode = previousTitleMode }
		}
		installedTitle = nil
		previousTitle = nil
		let buttons = [more, play, sort, toggle, done]
		item.rightBarButtonItems?.removeAll { buttons.contains($0) }
		owner = nil
	}

	private func updateToolbar(_ items: [Media], busy: Bool) {
		let field = search.searchBar.searchTextField
		if field.isEnabled == busy { field.isEnabled = !busy }
		if model.isSelecting {
			let total = items.count(where: \.isVideo)
			let selected = model.selectedItems
			toggle.title = total > 0 && selected.count == total ? String(localized: "Deselect All") : String(localized: "Select All")
			toggle.isEnabled = !busy && total > 0
			done.isEnabled = !busy
			selection?.update(total: total, selected: selected.count, hasPlayable: selected.contains(where: \.isPlayableVideo), busy: busy)
		} else {
			play.isEnabled = !busy && items.contains(where: \.isPlayableVideo)
			sort.isEnabled = !busy
			if sort.menu == nil || lastSortMenuOrder != model.sortOrder {
				lastSortMenuOrder = model.sortOrder
				sort.menu = UIMenu(children: FavoriteDetailViewModel.SortOrder.allCases.map { order in
					UIAction(title: order.label, state: order == model.sortOrder ? .on : .off) { [weak self] _ in
						guard let self, model.activeActionID == nil else { return }
						model.setSortOrder(order)
					}
				})
			}
			let moreKey = MoreMenuKey(
				canUnsubscribe: model.canUnsubscribe,
				ownsFolder: model.ownsFolder,
				canSelect: items.contains(where: \.isVideo),
				canEdit: model.canEditFolder,
				title: model.displayTitle
			)
			if more.menu == nil || lastMoreMenuKey != moreKey {
				lastMoreMenuKey = moreKey
				lastMoreMenuHasActions = moreKey.canUnsubscribe || moreKey.ownsFolder
				more.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
					guard let self, !closed, model.isCurrentAccount else { completion([]); return }
					completion(folderActions(canSelect: moreKey.canSelect))
				}])
			}
			more.isEnabled = !busy && lastMoreMenuHasActions
		}
		installNavigation()
	}

	func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
		guard searchBar.searchTextField.markedTextRange == nil else { return }
		if model.isSeason || searchText.isEmpty { submit(searchText) }
	}

	func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
		guard searchBar.searchTextField.markedTextRange == nil else { return }
		submit(searchBar.text ?? "")
		searchBar.resignFirstResponder()
	}

	func searchBarCancelButtonClicked(_ searchBar: UISearchBar) { submit("") }

	private func submit(_ text: String) {
		let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
		guard model.activeActionID == nil, query != (model.activeKeyword ?? "") else { return }
		model.search(query)
	}

	static func card(_ item: Media, owned: Bool, busy: Bool, selection: Set<String>?) -> MineLibraryCardItem {
		let selecting = selection != nil
		let author = item.upper?.name?.trimmingCharacters(in: .whitespacesAndNewlines)
		let stats = item.cntInfo
		let hasStats = stats?.play != nil || stats?.danmaku != nil
		let menu = !selecting && (item.isPlayableVideo || (item.isVideo && owned) || (item.upper?.mid ?? 0) > 0)
		return MineLibraryCardItem(
			id: .string(item.resourceKey), title: item.title, sources: VideoCoverSources(widescreen: item.cover ?? ""),
			duration: item.duration ?? 0, subtitle: author?.isEmpty == false ? author : nil,
			footer: hasStats ? .stats(play: stats?.play, danmaku: stats?.danmaku) : .none,
			isSelectable: selecting ? item.isVideo && !busy : item.isPlayableVideo,
			selectionMark: selection?.contains(item.resourceKey), isUnavailable: !item.isPlayableVideo,
			statusBadge: item.isPlayableVideo ? nil : String(localized: "Unavailable"), statusBadgeStyle: .warning,
			hasTrailingMenu: menu, trailingMenuAccessibilityLabel: menu ? String(localized: "More actions for \(item.title)") : nil,
			isTrailingMenuEnabled: !busy, menuRevision: owned ? 1 : 0,
			allowsSwipeDelete: !selecting && owned && !busy && item.isVideo, swipeDeleteTitle: String(localized: "Remove")
		)
	}

	private func updateRows(_ items: [Media], busy: Bool) {
		let owned = model.ownsFolder
		let selection = model.isSelecting ? model.selectedResourceKeys : nil
		let key = CardKey(revision: model.itemsRevision, keyword: model.activeKeyword,
						  owned: owned, busy: busy, selection: selection)
		if lastCardKey != key {
			cards = items.map { Self.card($0, owned: owned, busy: busy, selection: selection) }
			lastCardKey = key
		}
		let state = LibraryPageState.favoriteDetail(
			hasRows: !items.isEmpty, initial: model.items.isEmpty && (model.isLoading || !model.hasAttempted),
			loading: model.isLoading, error: model.canRetryLoading ? model.loadError ?? String(localized: "Load Failed") : nil,
			keyword: model.activeKeyword, canContinue: model.hasLoaded && model.hasMore
		)
		let generation = model.publishedGeneration
		let last = model.items.last?.resourceKey
		let config = MineLibrarySectionedFeedConfig(
			sections: [MineLibraryRowSection(id: "favorites", title: nil, items: cards)],
			placeholderCount: state.placeholderCount,
			placeholderLabel: String(format: String(localized: "Loading %@"), model.displayTitle),
			footerState: state.footer, coverPresentation: CoverPresentationStore.shared.presentation,
			onNearEndAppear: { [model] in
				guard let last else { return }
				Task { await model.loadMore(after: last, generation: generation) }
			},
			onFooterAction: { [model] in Task { await model.retry() } },
			onSelectItem: { [weak self] id in self?.select(id) },
			makeTrailingMenu: { [weak self] id, source in self?.itemMenu(id, source: source) },
			makeContextMenu: { [weak self] id in self?.itemMenu(id, source: nil) },
			onSwipeDelete: { [weak self] id in
				guard let self, !model.isSelecting, let item = media(id),
					  let request = model.actionRequest(.remove, item: item) else { return }
				model.startAction(request)
			}
		)
		page.update(config: config, state: state, history: nil, accent: .biliAccent)
	}

	private func media(_ id: MineRowID) -> Media? {
		guard case .string(let key) = id else { return nil }
		return model.displayedItems.first { $0.resourceKey == key }
	}

	private func select(_ id: MineRowID) {
		guard let item = media(id), model.isCurrentAccount else { return }
		if model.isSelecting {
			guard model.canMutate, item.isVideo else { return }
			UISelectionFeedbackGenerator().selectionChanged()
			model.toggleSelection(for: item)
		} else if let target = favoriteRouteTarget(item) {
			let zoom = page.zoomSource(for: id)
			coordinator.navigateToVideo(zoom.id.map(target.opening(from:)) ?? target)
		}
	}
}

private extension FavoriteDetailPageController {
	func folderActions(canSelect: Bool) -> [UIAction] {
		if model.canUnsubscribe {
			return [UIAction(title: String(localized: "Unsubscribe"), image: UIImage(systemName: "star.slash"),
							 attributes: .destructive) { [weak self] action in
				guard let self else { return }
				confirm(String(format: String(localized: "Unsubscribe from “%@”?"), model.displayTitle), action.title) { page in
					Task { [weak page] in
						guard await page?.model.unsubscribe() == true else { return }
						try? await Task.sleep(for: .milliseconds(650))
						guard let page, !Task.isCancelled, page.model.isCurrentAccount, let owner = page.owner,
							  owner.navigationController?.topViewController === owner else { return }
						page.onDismiss?()
					}
				}
			}]
		}
		guard model.ownsFolder else { return [] }
		var actions = [
			UIAction(title: String(localized: "Select"), image: UIImage(systemName: "checkmark.circle"),
					 attributes: canSelect ? [] : .disabled) { [weak self] _ in self?.model.enterSelectionMode() },
			UIAction(title: String(localized: "Smart Batch Organize"), image: UIImage(systemName: "slider.horizontal.3")) {
				[weak self] _ in self?.presentSmartBatch()
			},
		]
		if model.canEditFolder {
			actions.append(UIAction(title: String(localized: "Edit Folder"), image: UIImage(systemName: "pencil")) {
				[weak self] _ in self?.presentFolderEditor()
			})
		}
		actions.append(UIAction(title: String(localized: "Clean Invalid Videos"), image: UIImage(systemName: "sparkles")) {
			[weak self] action in
			self?.confirm(String(localized: "Clean all invalid videos in this folder?"), action.title) { page in
				Task { [model = page.model] in await model.cleanInvalidVideos() }
			}
		})
		return actions
	}

	func perform(_ command: FavoriteSelectionBar.Command, source: UIButton) {
		guard model.isSelecting, model.canMutate, model.ownsFolder else { return }
		switch command {
		case .organize: presentSmartBatch()
		case .toggleAll: model.toggleSelectAll()
		case .move, .copy:
			if let request = model.makeBatchTransferRequest(command == .move ? .move : .copy) {
				presentDestination(.batch(request))
			}
		case .later:
			let keys = model.selectedPlayableItems.map(\.resourceKey)
			Task { [model] in
				guard model.isSelecting, model.selectedPlayableItems.map(\.resourceKey) == keys else { return }
				await model.batchAddToWatchLater()
			}
		case .remove:
			let keys = model.selectedItems.map(\.resourceKey)
			guard !keys.isEmpty else { return }
			confirm(String(format: String(localized: "%lld selected"), keys.count),
					String(localized: "Remove from Folder"), source: source) { page in
				Task { [model = page.model] in
					guard model.isSelecting, model.selectedItems.map(\.resourceKey) == keys else { return }
					await model.batchRemoveSelected()
				}
			}
		}
	}

	func confirm(_ title: String, _ action: String, source: UIView? = nil,
				 perform: @escaping (FavoriteDetailPageController) -> Void) {
		guard model.canMutate, !closed, presentedViewController == nil else { return }
		let alert = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
		alert.addAction(UIAlertAction(title: action, style: .destructive) { [weak self] _ in
			guard let self, !closed, model.canMutate else { return }
			perform(self)
		})
		alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
		if let source, source.window != nil {
			alert.popoverPresentationController?.sourceView = source
			alert.popoverPresentationController?.sourceRect = source.bounds
		} else {
			alert.popoverPresentationController?.barButtonItem = more
		}
		present(alert, animated: true)
	}

	func itemMenu(_ id: MineRowID, source: UIView?) -> UIMenu? {
		guard !model.isSelecting, model.activeActionID == nil, let item = media(id) else { return nil }
		var actions: [UIAction] = []
		if item.isPlayableVideo, let url = URL(string: "https://www.bilibili.com/video/av\(item.id)") {
			actions.append(UIAction(title: ContentActionKind.share.title, image: UIImage(systemName: ContentActionKind.share.symbol())) {
				[weak source, model] _ in
				let link = SwiftPiliLinkActivityItemSource(url: url, title: model.displayTitle)
				ActivitySharePresenter.present(items: [link], sourceView: source)
			})
			actions.append(UIAction(title: String(localized: "Copy Link"), image: UIImage(systemName: "link")) { [model] _ in
				UIPasteboard.general.url = url
				model.notice = ToastMessage(text: String(localized: "Copied"), style: .success)
			})
			let mutations: [(FavoriteDetailViewModel.ActionKind, String)] = [
				(.watchLater, "clock"), (.save, ContentActionKind.favorite.symbol()), (.copy, "doc.on.doc"), (.move, "folder"),
			]
			for (kind, symbol) in mutations {
				guard let request = model.actionRequest(kind, item: item) else { continue }
				actions.append(UIAction(title: kind.title, image: UIImage(systemName: symbol)) { [weak self] _ in
					guard let self, !model.isSelecting, media(id)?.isPlayableVideo == true else { return }
					if kind == .watchLater { model.startAction(request) }
					else { presentDestination(.single(request)) }
				})
			}
		}
		if let mid = item.upper?.mid, mid > 0 {
			actions.append(UIAction(title: String(localized: "View Uploader"), image: UIImage(systemName: "person.crop.circle")) {
				[weak self] _ in self?.coordinator.navigate(to: .userSpace(mid))
			})
		}
		if let request = model.actionRequest(.remove, item: item) {
			actions.append(UIAction(title: request.kind.title, image: UIImage(systemName: "trash"), attributes: .destructive) {
				[weak self, weak source] action in
				self?.confirm(item.title, action.title, source: source) { page in
					guard !page.model.isSelecting, page.media(id) != nil else { return }
					page.model.startAction(request)
				}
			})
		}
		return actions.isEmpty ? nil : UIMenu(children: actions)
	}

	func presentSmartBatch() {
		guard model.canMutate, model.ownsFolder, let accountID = model.accountID,
			  let owner = model.sourceOwnerID else { return }
		let organizer = FavoriteBatchOrganizerViewModel(
			sourceMediaID: model.mediaID, sourceTitle: model.displayTitle, sourceOwnerMid: owner,
			accountID: accountID, partitions: model.partitions, reportedTotalCount: model.reportedMediaCount,
			isCurrent: { [model] in model.isCurrentAccount }
		) { [model] outcome in
			await model.handleSmartBatchMutation(outcome)
		}
		presentFolderSheet(FavoriteSmartBatchController(organizer: organizer))
	}

	func presentFolderEditor() {
		guard model.canMutate, let folder = model.editableFolder else { return }
		presentFolderSheet(FavoriteFolderEditorController(
			mode: .edit(folder), isCurrent: { [model] in model.canEditFolder },
			save: { [model] title, intro, privacy in
				try await model.editFolder(title: title, intro: intro, isPrivate: privacy)
				return nil
			}
		))
	}

	func presentDestination(_ request: FavoriteDetailViewModel.DestinationRequest) {
		guard model.canMutate, model.admits(request), let mid = Int(request.accountID), mid > 0 else { return }
		presentFolderSheet(FavoriteFolderPickerController(
			title: request.title,
			destination: .init(sourceID: model.mediaID) { [model] title, intro, privacy in
				guard model.canMutate, model.admits(request) else { throw CancellationError() }
				return try await UserAPI.createFavoriteFolderReturningFolder(
					title: title, intro: intro, isPrivate: privacy
				)
			},
			isCurrent: { [model] in model.admits(request) },
			load: { try await UserAPI.getFavorites(mid: mid).list ?? [] },
			save: { [model] id in try await model.performDestination(request, destinationID: id) }
		))
	}

	func playAll() {
		let entries = model.makePlayAllEntries()
		guard !entries.isEmpty else { return }
		let name = model.activeKeyword.map { "\(model.displayTitle) (\($0))" } ?? model.displayTitle
		_ = PlaylistQueueLauncher.shared.launch(playlistName: name, entries: entries, coordinator: coordinator)
	}
}

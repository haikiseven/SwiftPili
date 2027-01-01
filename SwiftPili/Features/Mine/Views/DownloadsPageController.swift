import Observation
import SwiftData
import SwiftUI
import UIKit

@MainActor
@Observable
final class DownloadsZoomSession {
	struct Source {
		let id = UUID()
		let frame: CGRect
		let file: DownloadFileSnapshot
	}

	private(set) var source: Source?
	private(set) weak var owner: DownloadsPageController?
	private var pending: DownloadFileSnapshot?

	func begin(_ file: DownloadFileSnapshot, frame: CGRect, page: DownloadsPageController) {
		guard page.acceptsActions, !frame.isEmpty else { return }
		owner = page
		pending = file
		source = Source(frame: frame, file: file)
	}

	func consume(_ id: UUID) -> (DownloadsPageController, DownloadFileSnapshot)? {
		guard source?.id == id, let pending else { return nil }
		guard let owner, owner.acceptsActions else {
			reset()
			return nil
		}
		// Keep the matched source for the return transition.
		self.pending = nil
		return (owner, pending)
	}

	func reset() {
		source = nil
		pending = nil
		owner = nil
	}
}

@MainActor
struct DownloadsPageModel {
	let modelContext: ModelContext
	let coordinator: AppCoordinator
	let currentMode: DownloadBrowseMode
	let currentSort: DownloadSortOption
	let tasks: [DownloadManager.ActiveDownload]
	let progress: DownloadExportPageProgress.Snapshot
	let exporting: Bool
	let presentation: CoverPresentation
	let clearance: CGFloat
	let zoomSession: DownloadsZoomSession?

	private var manager: DownloadManager { .shared }
	private var exports: DownloadExportCoordinator { .shared }
	private var downloads: [DownloadedVideo] { DownloadCatalog.shared(for: modelContext).items }

	func bind(_ page: DownloadsPageController) {
		guard page.acceptsActions else { return }
		let library = downloads
		let context = modelContext
		let files = library.map(\.fileSnapshot)
		let maintenance = DownloadsPageController.maintenance(for: library, files: files, backfill: runSilentMetadataBackfill)
		page.updateMaintenance(maintenance)
		page.resolveDownload = { id in
			let descriptor = FetchDescriptor<DownloadedVideo>(predicate: #Predicate { $0.id == id })
			return try? context.fetch(descriptor).first
		}
		if let file = page.exportSheet.file, !files.contains(file) { page.exportSheet.dismiss() }
		page.liveTasks = tasks
		page.bindSelection(ids: library.map(\.id)) { page in
			// Selection and search can render synchronously between save() and
			// the observation callback. Never reuse deleted SwiftData models.
			let library = downloads
			// Progress ticks refresh these numbers without binding the page again.
			let tasks = page.liveTasks
			let missing = page.brokenIDs
			let metrics = page.storageMetrics(for: library, hasTasks: !tasks.isEmpty)
			let query = page.query
			let active = tasks.filter { $0.matchesDownloadsQuery(query) }
			let completed = DownloadsView.filterAndSort(library, query: query, sort: currentSort)
			let isSelectionMode = page.selection != nil
			let batchSelection = page.selection ?? DownloadBatchSelectionState()
			let list = DownloadsCompletedList(
				completed: completed, mode: currentMode, sort: currentSort, broken: missing,
				selection: page.selection, exporting: exporting,
				uploaders: page.expandedUploaderIDs, series: page.expandedSeriesIDs, searching: !query.isEmpty,
				hasActive: !active.isEmpty, hasExports: progress.status != nil || !progress.artifacts.isEmpty
			)
			let toolbar = DownloadsToolbar.State(
				selecting: isSelectionMode, canSelect: !list.selectableIDs.isEmpty,
				allSelected: batchSelection.allSelected(in: list.selectableIDs), canPlay: !list.playable.isEmpty,
				sort: library.isEmpty ? nil : currentSort, hasMissing: !missing.isEmpty,
				canPause: tasks.contains { !$0.phase.isResumable }, canResume: tasks.contains { $0.phase.isResumable },
				canManageStorage: !library.isEmpty, storageSubtitle: metrics?.storageSubtitle
			)
			let summary = isSelectionMode ? DownloadsBatchSummary(
				selectedCount: batchSelection.count,
				playableCount: batchSelection.playableSelectedVideos(from: library, brokenIDs: missing).count,
				selectedBytes: batchSelection.totalSelectedBytes(from: library)
			) : nil
			page.toolbar.configure(toolbar, query: page.search)
			page.toolbar.onAction = { [weak page] action in
				guard let page, page.acceptsActions else { return }
				perform(action, list: list, page: page)
			}
			page.mode.onChange = { [weak page] mode in
				guard page?.acceptsActions == true else { return }
				UserDefaults.standard.set(mode.rawValue, forKey: DownloadBrowseMode.storageKey)
			}
			page.libraryBar.onPlayAll = { [weak page] in
				guard let page, page.acceptsActions else { return }
				perform(.play, list: list, page: page)
			}
			page.libraryBar.onSelectSort = { [weak page] option in
				guard let page, page.acceptsActions else { return }
				perform(.sort(option), list: list, page: page)
			}
			page.active.onBatchAction = { [weak page] batchAction in
				guard let page, page.acceptsActions else { return }
				switch batchAction {
				case .pauseAll: perform(.pauseAll, list: list, page: page)
				case .resumeAll: perform(.resumeAll, list: list, page: page)
				}
			}
			page.active.onAction = { [weak page] id, action in
				guard let page, page.acceptsActions, active.contains(where: { $0.id == id }),
					  let latest = manager.active.first(where: { $0.id == id }),
					  latest.downloadsActions.contains(action) else { return }
				switch action {
				case .pause: manager.pause(id: id)
				case .resume, .retry: manager.retry(id: id)
				case .details(let message): page.showFailure(message, task: latest)
				case .cancel: manager.cancel(id: id)
				}
			}
			page.exportProgress.saveToFiles = { [weak page] in page?.presentSaveToFiles($0) }
			page.onRow = { [weak page] row, action, frame in
				guard let page, page.acceptsActions else { return }
				perform(action, row: row, frame: frame, list: list, page: page)
			}
			page.onDelete = { [weak page] request in
				guard let page, page.acceptsActions else { return }
				deleteConfirmed(request, page: page)
			}
			page.batch.onPlay = { [weak page] in
				guard let page, page.acceptsActions else { return }
				playSelectedItems(page: page)
			}
			page.batch.onDelete = { [weak page] in
				guard let page, page.acceptsActions else { return }
				guard let batchSelection = page.selection else { return }
				let selected = batchSelection.selectedVideos(from: downloads)
				let title = String(format: String(localized: "Delete %lld selected downloads (%@)?"),
								   selected.count, DownloadsView.byteString(batchSelection.totalSelectedBytes(from: downloads)))
				page.confirm(.init(scope: .selected, files: selected.map(\.fileSnapshot), title: title,
								   action: String(localized: "Delete Selected")), source: page.batch.frame)
			}
			page.configure(list: list, tasks: active, metrics: metrics, browseMode: currentMode,
						   sort: currentSort, exports: page.latestExport ?? progress,
						   summary: summary, notice: nil, bottomClearance: clearance,
						   presentation: presentation, accent: .biliAccent)
		}
	}

	func completeZoom(_ id: UUID) {
		guard let (page, file) = zoomSession?.consume(id) else { return }
		let completed = DownloadsView.filterAndSort(downloads, query: page.query, sort: currentSort)
		guard let item = completed.first(where: { $0.fileSnapshot == file }) else {
			zoomSession?.reset()
			return
		}
		open(item, in: completed, page: page, zoom: RouteZoomSource(id: id))
	}

	static func pauseOrder(_ tasks: [DownloadManager.ActiveDownload]) -> [String] {
		let queued = tasks.filter { $0.phase == .queued }
		let running = tasks.filter { $0.phase.isActivelyRunning }
		return (queued + running).map(\.id)
	}

	private func perform(_ action: DownloadsToolbarAction, list: DownloadsCompletedList, page: DownloadsPageController) {
		switch action {
		case .play:
			if let first = list.playable.first(where: { $0.modelContext === modelContext && !$0.isDeleted }) {
				open(first, in: list.playable, page: page, queueTitle: String(localized: "Downloads"))
			}
		case .select: page.select(.begin)
		case .done: page.select(.finish)
		case .toggleAll: page.select(.all(list.selectableIDs))
		case .sort(let option): UserDefaults.standard.set(option.rawValue, forKey: DownloadSortOption.storageKey)
		case .pauseAll:
			for id in Self.pauseOrder(manager.active) { manager.pause(id: id) }
		case .resumeAll:
			for item in manager.active where item.phase.isResumable { manager.retry(id: item.id) }
		case .clean:
			let files = downloads.filter { page.brokenIDs.contains($0.id) }.map(\.fileSnapshot)
			let title = String(format: String(localized: "Remove %d downloads with missing files?"), files.count)
			page.confirm(.init(scope: .missing, files: files, title: title, action: String(localized: "Clean Missing")))
		case .manageStorage:
			presentCleanup(page: page)
		}
	}

	private func presentCleanup(page: DownloadsPageController) {
		let context = modelContext
		page.presentStorageCleanup(
			provider: { [weak page] in
				let latest = (try? context.fetch(FetchDescriptor<DownloadedVideo>())) ?? []
				return DownloadsStorageCleanupPlan(
					library: latest,
					brokenIDs: page?.brokenIDs ?? [],
					availableBytes: page?.availableCapacityBytes
				)
			},
			onDelete: { [weak page] request in
				guard let page, page.acceptsActions else { return }
				deleteConfirmed(request, page: page)
			}
		)
	}

	private func perform(_ action: DownloadsRowAction, row: DownloadsCompletedRow, frame: CGRect,
						 list: DownloadsCompletedList, page: DownloadsPageController) {
		switch row.kind {
		case .archive: UserDefaults.standard.set(DownloadBrowseMode.series.rawValue, forKey: DownloadBrowseMode.storageKey)
		case .video(let file, let parent):
			let shown = parent.flatMap { list.groups[$0] } ?? list.completed
			guard let item = shown.first(where: {
				$0.modelContext === modelContext && !$0.isDeleted && $0.fileSnapshot == file
			}) else { return }
			if page.selection != nil {
				if action == .select { page.select(.toggle(file.id)) }
				return
			}
			switch action {
			case .open:
				if parent == nil, let zoomSession, !frame.isEmpty {
					let target = (page.tabBarController as? ShellTabController)?.view
					let source = target.map { page.view.convert(frame, to: $0) } ?? frame
					zoomSession.begin(file, frame: source, page: page)
					if let id = zoomSession.source?.id { completeZoom(id) }
				} else {
					open(item, in: shown, page: page, queueTitle: parent.flatMap { list.queueTitles[$0] })
				}
			case .export:
				guard row.canExport, !exports.hasActiveOperation, !page.brokenIDs.contains(file.id) else { return }
				page.presentExport(file)
			case .redownload: page.requestMutation(file, redownload: true, source: frame)
			case .delete: page.confirmDelete(file, source: frame)
			default: break
			}
		case .group(let key, let members):
			if action == .expand {
				switch key {
				case .uploader(let id): page.updateExpansion(.uploader(id))
				case .series(let id): page.updateExpansion(.series(id))
				}
				return
			}
			if page.selection != nil {
				if action == .select { page.select(.group(members.map(\.id))) }
				return
			}
			switch action {
			case .space:
				if let mid = row.mid { page.openUploader(mid, coordinator: coordinator) }
			case .queue:
				let playable = list.groups[key]?.filter {
					$0.modelContext === modelContext && !$0.isDeleted && !page.brokenIDs.contains($0.id)
				} ?? []
				let target: DownloadedVideo?
				if case .series = key {
					target = Self.preferredSeriesResumeEpisode(in: playable) ?? playable.first
				} else {
					target = playable.first
				}
				if let target { open(target, in: playable, page: page, queueTitle: row.title) }
			case .deleteGroup:
				let title: String
				switch key {
				case .uploader:
					title = String(format: String(localized: "Delete all %lld cached videos from “%@” (%@)?"),
								   members.count, row.title, DownloadsView.byteString(row.bytes))
				case .series:
					title = String(format: String(localized: "Delete all %d episodes in “%@”?"), members.count, row.title)
				}
				page.confirm(.init(scope: .group(key), files: members, title: title,
								   action: String(localized: "Delete All")), source: frame)
			default: break
			}
		}
	}

	private func deleteConfirmed(_ request: DownloadsDeletion, page: DownloadsPageController) {
		guard let latest = try? modelContext.fetch(FetchDescriptor<DownloadedVideo>()) else { return }
		let targets = request.targets(in: latest, broken: page.brokenIDs, locked: { exports.sourceIsLocked(downloadID: $0) })
		var removed = 0
		for item in targets {
			let id = item.id
			if manager.delete(item) {
				page.didDelete(id)
				removed += 1
			}
		}
		let text: String
		switch request.scope {
		case .selected:
			page.select(.finish)
			text = String(format: String(localized: "Removed %lld downloads"), removed)
		case .missing:
			text = String(format: String(localized: "Removed %d missing downloads"), removed)
		case .watched:
			text = String(format: String(localized: "Removed %lld watched downloads"), removed)
		case .group(let key):
			switch key {
			case .uploader(let id): page.updateExpansion(.uploader(id), collapse: true)
			case .series(let id): page.updateExpansion(.series(id), collapse: true)
			}
			text = String(localized: "Removed")
		}
		if removed > 0 { page.showNotice(ToastMessage(text: text, style: .success)) }
	}

	static func preferredSeriesResumeEpisode(in playable: [DownloadedVideo]) -> DownloadedVideo? {
		if let inProgress = playable.last(where: { $0.resumePositionSeconds > 0 && ($0.watchedFraction ?? 0) < 0.95 }) {
			return inProgress
		}
		if let lastFinishedIndex = playable.lastIndex(where: { ($0.watchedFraction ?? 0) >= 0.95 }),
		   lastFinishedIndex + 1 < playable.count {
			return playable[lastFinishedIndex + 1]
		}
		return playable.first
	}

	// MARK: - Actions & Navigation

	private func open(
		_ item: DownloadedVideo,
		in shown: [DownloadedVideo],
		page: DownloadsPageController,
		queueTitle: String? = nil,
		zoom: RouteZoomSource = .none
	) {
		page.openOffline(item, in: shown, coordinator: coordinator,
						 queueTitle: queueTitle, zoom: zoom)
	}

	private func playSelectedItems(page: DownloadsPageController) {
		guard let batchSelection = page.selection else { return }
		let playable = batchSelection.playableSelectedVideos(from: downloads, brokenIDs: page.brokenIDs)
		guard let first = playable.first else { return }
		let title = String(format: String(localized: "Selected Videos (%lld)"), playable.count)
		page.select(.finish)
		open(first, in: playable, page: page, queueTitle: title)
	}

	private func runSilentMetadataBackfill(forceRetry: Bool) async {
		await OfflineMetadataBackfill.shared.backfillIfNeeded(
			items: downloads,
			context: modelContext,
			forceRetry: forceRetry
		)
	}
}

@MainActor
final class DownloadsPageController: UIViewController, UIKitCollectionControllable, UITableViewDataSource {
	private var routeInput: NativeRouteInput?
	private var routeContextID: ObjectIdentifier?
	private let routeBinder = ObservationBinder<DownloadsPageModel?>()
	private let tasksBinder = ObservationBinder<[DownloadManager.ActiveDownload]>()
	private let exportBinder = ObservationBinder<DownloadExportPageProgress.Snapshot>()
	private var suspended = false
	private var synchronizing = false
	fileprivate var latestExport: DownloadExportPageProgress.Snapshot?
	private var preferences: (mode: DownloadBrowseMode, sort: DownloadSortOption) {
		let defaults = UserDefaults.standard
		return (DownloadBrowseMode(rawValue: defaults.string(forKey: DownloadBrowseMode.storageKey) ?? "") ?? .all,
				DownloadSortOption(rawValue: defaults.string(forKey: DownloadSortOption.storageKey) ?? "") ?? .recentlyAdded)
	}
	private var renderedPreferences: (mode: DownloadBrowseMode, sort: DownloadSortOption)?
	private var renderedStructure: [DownloadManager.ActiveDownload]?
	var liveTasks: [DownloadManager.ActiveDownload] = []

	func observeRoute(_ input: NativeRouteInput) {
		guard acceptsActions else { return }
		if routeInput == nil {
			NotificationCenter.default.addObserver(self, selector: #selector(defaultsChanged(_:)),
												   name: UserDefaults.didChangeNotification, object: nil)
		}
		routeInput = input
		renderRoute()
	}

	@objc nonisolated private func defaultsChanged(_ notification: Notification) {
		Task { @MainActor [weak self] in
			guard let self, let renderedPreferences, preferences != renderedPreferences else { return }
			renderRoute()
		}
	}

	func currentRouteModel(tasks: [DownloadManager.ActiveDownload]? = nil,
						   progress: DownloadExportPageProgress.Snapshot? = nil) -> DownloadsPageModel? {
		guard acceptsActions, let input = routeInput, case .downloads(let state) = input.destination else { return nil }
		let context = input.environment.modelContext
		let regular = viewIfLoaded.map { $0.traitCollection.horizontalSizeClass == .regular }
			?? (input.environment.horizontalSizeClass == .regular)
		let sidebar = ShellNavigationPolicy.showsSidebar(
			isPad: DeviceCapability.supportsSidebarNavigation,
			isRegularWidth: regular
		)
		let options = preferences
		let resolvedProgress = progress ?? .current(.shared)
		let zoom = DetailTransitionStyle.current.allowsZoom(input.motion)
		return DownloadsPageModel(
			modelContext: context, coordinator: input.coordinator,
			currentMode: options.mode, currentSort: options.sort, tasks: tasks ?? DownloadManager.shared.active,
			progress: resolvedProgress, exporting: resolvedProgress.hasActiveOperation,
			presentation: CoverPresentationStore.shared.presentation,
			clearance: sidebar ? 0 : SettingsScaffoldingMetrics.floatingTabBarClearance,
			zoomSession: zoom ? state.zoomSession : nil
		)
	}

	private func renderRoute() {
		guard acceptsActions, !suspended, !synchronizing, let input = routeInput else { return }
		synchronizing = true
		defer { synchronizing = false }
		liveTasks = DownloadManager.shared.active
		latestExport = .current(.shared)
		if !tasksBinder.isActive {
			tasksBinder.start(derive: { DownloadManager.shared.active }, apply: { [weak self] tasks, _ in
				self?.handleActiveTasksUpdate(tasks)
			})
			exportBinder.start(derive: { .current(.shared) }, apply: { [weak self] progress, _ in
				self?.handleExportUpdate(progress)
			})
		} else {
			if tasksBinder.isSuspended { tasksBinder.resume() }
			if exportBinder.isSuspended { exportBinder.resume() }
		}
		let contextID = ObjectIdentifier(input.environment.modelContext)
		if !routeBinder.isActive || routeContextID != contextID {
			routeContextID = contextID
			let catalog = DownloadCatalog.shared(for: input.environment.modelContext)
			routeBinder.start(derive: { [weak self] in
				guard let self else { return nil }
				// Track membership and row edits even when SwiftData keeps the same object identities.
				for item in catalog.items {
					_ = (item.fileSnapshot, item.title, item.ownerName, item.ownerMid, item.ownerAvatarURL,
						 item.coverURL, item.fileSizeBytes, item.durationSeconds, item.resumePositionSeconds,
						 item.seasonId, item.seasonTitle, item.isBangumi, item.epId, item.partIndex, item.partTitle,
						 item.qualityCode, item.qualityLabel, item.videoWidth, item.videoHeight, item.aid, item.bvid, item.cid)
				}
				_ = AccentStore.shared.semanticAccent
				return currentRouteModel(tasks: liveTasks, progress: latestExport)
			}, apply: { [weak self] model, _ in
				guard let self, let model, acceptsActions, !suspended else { return }
				renderedPreferences = (model.currentMode, model.currentSort)
				model.bind(self)
				renderedStructure = model.tasks.map(\.downloadsStructure)
			})
		} else if routeBinder.isSuspended {
			routeBinder.resume(forceApply: true)
		} else {
			routeBinder.invalidate(forceApply: true)
		}
	}

	private func handleExportUpdate(_ progress: DownloadExportPageProgress.Snapshot) {
		guard acceptsActions, !suspended, !synchronizing else { return }
		guard progress.structure == latestExport?.structure else {
			latestExport = progress
			renderRoute()
			return
		}
		latestExport = progress
		if exportProgress.isViewLoaded { exportProgress.render(progress) }
	}

	private func handleActiveTasksUpdate(_ tasks: [DownloadManager.ActiveDownload]) {
		guard acceptsActions, !suspended, !synchronizing else { return }
		guard isViewLoaded, let renderedStructure,
			  DownloadsPageController.isProgressOnly(tasks, since: renderedStructure) else {
			renderRoute()
			return
		}
		liveTasks = tasks
		let text = query
		if active.updateProgress(tasks.filter { $0.matchesDownloadsQuery(text) }) { markHeaderDirty() }
	}

	/// Only the transfer numbers moved: same tasks, order, phases and metadata as the rendered page.
	static func isProgressOnly(_ tasks: [DownloadManager.ActiveDownload],
							   since rendered: [DownloadManager.ActiveDownload]) -> Bool {
		tasks.count == rendered.count && !zip(tasks, rendered).contains { $0.downloadsStructure != $1 }
	}

	let toolbar: DownloadsToolbar

	init(search: LibraryNavigationSearch = LibraryNavigationSearch()) {
		toolbar = DownloadsToolbar(navigationSearch: search)
		super.init(nibName: nil, bundle: nil)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	let batch = DownloadsBatchView()
	let mode = DownloadsModeControl()
	let libraryBar = DownloadsLibraryHeaderBar()
	let active = DownloadsActiveSection()
	let exportProgress = DownloadExportPageProgress(saveToFiles: { _ in })
	let identity = DownloadsIdentity.current
	private(set) var retired = false
	private(set) var selection: DownloadBatchSelectionState?
	private var renderPage: ((DownloadsPageController) -> Void)?
	private(set) var search = ""
	var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
	private(set) var expandedUploaderIDs: Set<String> = []
	private(set) var expandedSeriesIDs: Set<String> = []

	func updateSearch(_ text: String) {
		guard acceptsActions, search != text else { return }
		search = text
		renderPage?(self)
	}

	enum Group { case uploader(String), series(String) }

	func updateExpansion(_ group: Group, collapse: Bool = false) {
		guard acceptsActions else { return }
		switch group {
		case .uploader(let id):
			if collapse && !expandedUploaderIDs.contains(id) { return }
			expandedUploaderIDs.formSymmetricDifference([id])
		case .series(let id):
			if collapse && !expandedSeriesIDs.contains(id) { return }
			expandedSeriesIDs.formSymmetricDifference([id])
		}
		renderPage?(self)
	}

	func bindSelection(ids: [String], render: @escaping (DownloadsPageController) -> Void) {
		guard acceptsActions else { return }
		// Use the entire library, not the current search results.
		if ids.isEmpty { selection = nil }
		else if selection != nil { selection?.prune(validIDs: Set(ids)) }
		renderPage = render
		toolbar.onSearch = { [weak self] in self?.updateSearch($0) }
		render(self)
	}

	enum SelectionAction {
		case begin, finish, toggle(String), group([String]), all([String])
	}

	func select(_ action: SelectionAction) {
		guard acceptsActions else { return }
		let previous = selection
		switch action {
		case .begin:
			if selection == nil { selection = DownloadBatchSelectionState() }
		case .finish: selection = nil
		case .toggle(let id): selection?.toggle(id)
		case .group(let ids): selection?.toggleGroup(ids)
		case .all(let ids):
			if selection?.allSelected(in: ids) == true { selection?.deselectAll() }
			else { selection?.selectAll(ids) }
		}
		if previous != selection { renderPage?(self) }
	}
	weak var downloadAlert: UIAlertController?
	let exportSheet = DownloadExportSheet()
	var filePicker: DownloadExportFilePicker.Coordinator?
	var resolveDownload: ((String) -> DownloadedVideo?)?
	private(set) var brokenIDs: Set<String> = []
	private(set) var availableCapacityBytes: Int64?
	private var fileRevision = 0
	private var capacityRevision = 0
	private var storageSummary: OfflineStorageOverviewMetrics?
	var onMissing: ((String) -> Void)? {
		{ [weak self] id in self?.setMissing(true, id: id) }
	}

	private func setMissing(_ missing: Bool, id: String) {
		guard acceptsActions else { return }
		fileRevision &+= 1
		guard brokenIDs.contains(id) != missing else { return }
		if missing { brokenIDs.insert(id) } else { brokenIDs.remove(id) }
		renderPage?(self)
	}

	func didDelete(_ id: String) {
		// The query will render the new library after the deletion batch.
		fileRevision &+= 1
		brokenIDs.remove(id)
	}
	private let header = UIView()
	private let exporting = UILabel()
	private var empty: UIContentUnavailableView?
	private var headerSections: [UIView] {
		[active, exporting, exportProgress.viewIfLoaded, libraryBar, empty].compactMap { $0 }
	}
	private var toast: NativeToastView?
	private let refresh = UIRefreshControl()
	private let table = UITableView(frame: .zero, style: .plain)
	private var environment = UIKitHostEnvironment()
	private(set) var refreshTask: Task<Void, Never>?
	private var visible = false
	private var maintenance: Maintenance?
	private var fileTask: Task<Void, Never>?
	private var capacityTask: Task<Void, Never>?
	private var metadataTask: Task<Void, Never>?
	private var noticeTask: Task<Void, Never>?
	private var displayedNotice: ToastMessage?

	struct Maintenance {
		let files: [DownloadFileSnapshot]
		let storageKey: Int64
		let metadataKey: String
		var checkFiles: @MainActor ([DownloadFileSnapshot]) async -> Set<String>? = { files in
			guard let valid = try? await DownloadFileSnapshot.validSnapshots(in: files) else { return nil }
			return Set(files.filter { !valid.contains($0) }.map(\.id))
		}
		var checkCapacity: @MainActor () async -> Int64? = {
			await Task.detached(priority: .utility) {
				DownloadStore.availableCapacityForImportantUsage()
			}.value
		}
		let backfill: @MainActor (Bool) async -> Void
	}

	func storageMetrics(for library: [DownloadedVideo], hasTasks: Bool) -> OfflineStorageOverviewMetrics? {
		guard !library.isEmpty || hasTasks else { return nil }
		return OfflineStorageOverviewMetrics(
			offlineBytes: library.reduce(Int64(0)) { $0 + max(0, $1.fileSizeBytes) },
			completedCount: library.count, availableBytes: availableCapacityBytes
		)
	}

	private func refreshFiles() async {
		guard let maintenance else { return }
		fileRevision &+= 1
		let revision = fileRevision
		guard let missing = await maintenance.checkFiles(maintenance.files),
			  !Task.isCancelled, acceptsActions, revision == fileRevision,
			  self.maintenance?.files == maintenance.files, missing != brokenIDs else { return }
		brokenIDs = missing
		renderPage?(self)
	}

	private func refreshCapacity() async {
		guard let maintenance else { return }
		capacityRevision &+= 1
		let revision = capacityRevision
		let bytes = await maintenance.checkCapacity()
		guard !Task.isCancelled, acceptsActions, revision == capacityRevision,
			  self.maintenance?.storageKey == maintenance.storageKey, bytes != availableCapacityBytes else { return }
		availableCapacityBytes = bytes
		if let storageSummary {
			let metrics = OfflineStorageOverviewMetrics(offlineBytes: storageSummary.offlineBytes,
														completedCount: storageSummary.completedCount, availableBytes: bytes)
			self.storageSummary = metrics
			toolbar.updateStorageSubtitle(metrics.storageSubtitle, query: search)
		}
	}

	static func maintenance(for library: [DownloadedVideo], files: [DownloadFileSnapshot],
							backfill: @escaping @MainActor (Bool) async -> Void) -> Maintenance {
		Maintenance(
			files: files,
			storageKey: library.reduce(Int64(library.count)) { $0 &+ $1.fileSizeBytes },
			metadataKey: library.filter(\.needsUploaderMetadataBackfill).map(\.id).sorted().joined(separator: "|"),
			backfill: backfill
		)
	}

	func updateMaintenance(_ next: Maintenance) {
		guard acceptsActions else { return }
		let previous = maintenance
		maintenance = next
		guard visible else { return }
		startMaintenance(next, replacing: previous)
	}

	private func startMaintenance(_ next: Maintenance, replacing previous: Maintenance?) {
		if previous?.files != next.files {
			fileTask?.cancel()
			fileTask = Task { [weak self] in
				guard !Task.isCancelled, self?.acceptsActions == true else { return }
				await self?.refreshFiles()
			}
		}
		if previous?.storageKey != next.storageKey {
			capacityTask?.cancel()
			capacityTask = Task { [weak self] in
				guard !Task.isCancelled, self?.acceptsActions == true else { return }
				await self?.refreshCapacity()
			}
		}
		if previous?.metadataKey != next.metadataKey {
			let pending = metadataTask
			pending?.cancel()
			metadataTask = Task { [weak self] in
				// The shared backfill rejects overlapping runs.
				await pending?.value
				guard !Task.isCancelled, self?.acceptsActions == true else { return }
				await next.backfill(false)
			}
		}
	}

	private func stopMaintenance() {
		visible = false
		fileTask?.cancel()
		capacityTask?.cancel()
		metadataTask?.cancel()
		refreshTask?.cancel()
		refreshTask = nil
		refresh.endRefreshing()
		noticeTask?.cancel()
		displayedNotice = nil
		toast?.configure(nil)
		toast?.isHidden = true
	}

	func showNotice(_ message: ToastMessage) {
		guard acceptsActions, displayedNotice?.id != message.id else { return }
		noticeTask?.cancel()
		displayedNotice = message
		if toast == nil {
			let banner = NativeToastView()
			view.addSubview(banner)
			toast = banner
		}
		toast?.configure(message)
		toast?.isHidden = false
		viewIfLoaded?.setNeedsLayout()
		noticeTask = Task { [weak self] in
			try? await Task.sleep(for: .seconds(2))
			guard !Task.isCancelled, let self, displayedNotice?.id == message.id else { return }
			displayedNotice = nil
			toast?.configure(nil)
			toast?.isHidden = true
		}
	}
	private var rows: [DownloadsCompletedRow] = []
	private var lines: [[DownloadsCompletedRow]] = []
	private var columns = 1
	private var groupedColumns = 1
	private var presentation = CoverPresentationStore.shared.presentation
	private var accent: UIColor = .biliAccent
	private var bottomClearance: CGFloat = 0
	private var emptyState: DownloadsCompletedList.Empty?
	private var needsReload = false
	private var needsReconfigure = false
	var onRow: ((DownloadsCompletedRow, DownloadsRowAction, CGRect) -> Void)?
	var onDelete: ((DownloadsDeletion) -> Void)?

	override func viewDidLoad() {
		super.viewDidLoad()
		view.trackDivisionLayout()
		view.backgroundColor = .systemBackground
		table.backgroundColor = .clear
		table.separatorStyle = .none
		table.allowsSelection = false
		table.estimatedRowHeight = 120
		table.rowHeight = UITableView.automaticDimension
		table.contentInsetAdjustmentBehavior = .never
		if #available(iOS 26.0, *) { table.topEdgeEffect.isHidden = true }
		table.register(DownloadsLineCell.self, forCellReuseIdentifier: DownloadsLineCell.reuseID)
		table.dataSource = self
		table.refreshControl = refresh
		refresh.addAction(UIAction { [weak self] _ in self?.refreshPage() }, for: .valueChanged)
		for child in [table, mode, batch] { view.addSubview(child) }
		bindBottomScrollView(table)
		active.collapsesMultipleTasks = true
		active.onToggleExpanded = { [weak self] in
			self?.markHeaderDirty()
		}
		for child in headerSections { header.addSubview(child) }
		exporting.text = String(localized: "Export")
		exporting.accessibilityTraits.insert(.header)
		exporting.textColor = .label
		exporting.numberOfLines = 0
		mode.isHidden = true
		libraryBar.isHidden = true
		batch.isHidden = true
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitHorizontalSizeClass.self]) {
			(page: DownloadsPageController, _) in
			page.needsReload = true
			page.renderRoute()
			page.view.setNeedsLayout()
		}
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		self.environment = environment
		table.keyboardDismissMode = environment.keyboardDismissMode
		table.scrollsToTop = environment.isActive && environment.isTabSelected
		viewIfLoaded?.setNeedsLayout()
	}

	func openUploader(_ mid: Int, coordinator: AppCoordinator) {
		guard acceptsActions, mid > 0 else { return }
		coordinator.navigate(to: .userSpace(mid))
	}

	func openOffline(_ item: DownloadedVideo, in shown: [DownloadedVideo],
					 coordinator: AppCoordinator, queueTitle: String?, zoom: RouteZoomSource) {
		guard acceptsActions, item.modelContext != nil, !item.isDeleted else { return }
		guard item.fileSnapshot.filesExist else {
			setMissing(true, id: item.id)
			showUnavailable(item.fileSnapshot)
			return
		}
		setMissing(false, id: item.id)
		let sequence = shown.compactMap { candidate -> OfflinePortraitPagingItem? in
			guard candidate.modelContext != nil, !candidate.isDeleted, !brokenIDs.contains(candidate.id) else { return nil }
			return OfflinePortraitPagingItem(
				downloadID: candidate.id,
				preview: .init(
					title: candidate.title,
					coverURL: OfflineDetailSnapshot.coverURL(for: candidate)?.absoluteString ?? "",
					ownerName: candidate.ownerName,
					durationSeconds: candidate.durationSeconds,
					aspectRatioHint: candidate.aspectRatioHint
				)
			)
		}
		if let context = OfflinePortraitPagingContext(
			items: sequence,
			selectedID: item.id,
			queueTitle: queueTitle
		) {
			coordinator.navigate(to: .offlinePager(context, zoom: zoom))
		} else {
			coordinator.navigate(to: .offlinePlayer(item.id, zoom: zoom))
		}
	}

	private func refreshPage() {
		guard refreshTask == nil, acceptsActions else { return }
		refreshTask = Task { [weak self, refresh = environment.onRefresh] in
			guard !Task.isCancelled, self?.acceptsActions == true else { return }
			// The downloads page owns pull-to-refresh; an inherited action is only a fallback.
			if self?.maintenance != nil {
				await self?.refreshFiles()
				guard !Task.isCancelled, self?.acceptsActions == true else { return }
				await self?.refreshCapacity()
				guard !Task.isCancelled, self?.acceptsActions == true else { return }
				await self?.maintenance?.backfill(true)
			} else if let refresh {
				_ = await refresh()
			}
			guard !Task.isCancelled else { return }
			self?.refresh.endRefreshing()
			self?.refreshTask = nil
		}
	}

	override func didMove(toParent parent: UIViewController?) {
		super.didMove(toParent: parent)
		// Joining the host happens before the push, so the search row is there on the first frame.
		if parent != nil { toolbar.install(on: libraryChromeOwner) }
	}

	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
		routeBinder.defersChanges = animated
		tasksBinder.defersChanges = animated
		exportBinder.defersChanges = animated
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		if suspended {
			suspended = false
			renderRoute()
			transitionCoordinator?.notifyWhenInteractionChanges { [weak self] ctx in
				guard let self, ctx.isCancelled, !self.retired else { return }
				self.suspended = true
				self.routeBinder.suspend()
				self.tasksBinder.suspend()
				self.exportBinder.suspend()
			}
		}
		toolbar.install(on: libraryChromeOwner)
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		guard acceptsActions else { return }
		routeBinder.defersChanges = false
		tasksBinder.defersChanges = false
		exportBinder.defersChanges = false
		toolbar.install(on: libraryChromeOwner)
		guard !visible else { return }
		visible = true
		if let maintenance { startMaintenance(maintenance, replacing: nil) }
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		suspended = true
		routeBinder.suspend()
		tasksBinder.suspend()
		exportBinder.suspend()
		stopMaintenance()
	}

	func configure(list: DownloadsCompletedList, tasks: [DownloadManager.ActiveDownload],
				   metrics: OfflineStorageOverviewMetrics?, browseMode: DownloadBrowseMode,
				   sort: DownloadSortOption = .recentlyAdded,
				   exports: DownloadExportPageProgress.Snapshot, summary: DownloadsBatchSummary?,
				   notice: ToastMessage?, bottomClearance: CGFloat, presentation: CoverPresentation, accent: UIColor) {
		loadViewIfNeeded()
		if self.presentation != presentation || self.accent != accent {
			self.presentation = presentation
			self.accent = accent
			needsReload = true
		}
		if rows != list.rows {
			rows = list.rows
			needsReconfigure = true
		}
		self.bottomClearance = bottomClearance
		view.tintColor = accent
		active.configure(tasks, presentation: presentation, accent: accent)
		storageSummary = metrics
		let hasCompletedLibrary = (metrics?.completedCount ?? 0) > 0
		mode.isHidden = !hasCompletedLibrary
		if hasCompletedLibrary { mode.select(browseMode) }
		let hasExports = exports.status != nil || !exports.artifacts.isEmpty
		exporting.isHidden = !hasExports
		if hasExports, exportProgress.parent == nil {
			addChild(exportProgress)
			header.insertSubview(exportProgress.view, belowSubview: libraryBar)
			exportProgress.didMove(toParent: self)
		}
		if exportProgress.parent != nil {
			exportProgress.view.isHidden = !hasExports
			exportProgress.render(exports)
		}
		libraryBar.isHidden = list.completed.isEmpty
		if !list.completed.isEmpty {
			libraryBar.configure(count: list.completed.count, canPlayAll: !list.playable.isEmpty && summary == nil,
								 sort: sort, accent: accent)
		}
		if emptyState != list.empty { configureEmpty(list.empty) }
		batch.isHidden = summary == nil
		if let summary { batch.configure(summary, accent: accent) }
		if let notice { showNotice(notice) }
		toolbar.install(on: libraryChromeOwner)
		markHeaderDirty()
	}

	private func configureEmpty(_ state: DownloadsCompletedList.Empty?) {
		emptyState = state
		guard let state else {
			empty?.removeFromSuperview()
			empty = nil
			return
		}
		var config = UIContentUnavailableConfiguration.empty()
		config.background = .clear()
		switch state {
		case .matches:
			config.image = UIImage(systemName: "magnifyingglass")
			config.text = String(localized: "No Matches")
			config.secondaryText = String(localized: "No downloads match your search.")
		case .downloads:
			config.image = UIImage(systemName: "arrow.down.circle")
			config.text = String(localized: "No Downloads")
			config.secondaryText = String(localized: "Videos you download for offline viewing appear here.")
		case .uploaders:
			config.image = UIImage(systemName: "person.2")
			config.text = String(localized: "No Creator Videos")
			config.secondaryText = String(localized: "Downloaded creator videos are grouped by uploader here.")
		case .series:
			config.image = UIImage(systemName: "rectangle.stack")
			config.text = String(localized: "No Series or Multi-Part Videos")
			config.secondaryText = String(localized: "Multi-part uploads and Bangumi seasons appear here.")
			config.button = .bordered()
			config.button.title = String(localized: "View All Videos")
			config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.mode.onChange?(.all) }
		}
		if let empty {
			empty.configuration = config
		} else {
			let message = UIContentUnavailableView(configuration: config)
			header.addSubview(message)
			empty = message
		}
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		let safe = view.safeAreaLayoutGuide.layoutFrame
		guard safe.width > 0 else { return }
		let rowsLayout = LibraryRowDivision.resolve(safe: safe, contentWidth: LibraryRowMetrics.contentWidth(for: safe.width),
												   division: view.activeVerticalDivision, gap: DownloadsView.gridHorizontalHalfGap * 2,
												   minimumCard: traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 320 : 240)
		let rowFrame = rowsLayout.frame
		let content = rowFrame.width
		let count = rowsLayout.columns ?? FeedColumnPolicy.homeColumns(.videoRow, width: content + AppSpacing.m,
			divided: false,
			accessibility: traitCollection.preferredContentSizeCategory.isAccessibilityCategory)
		active.columnCount = count
		let groupCount = rowsLayout.columns ?? 1
		let resized = table.bounds.width != content || columns != count || groupedColumns != groupCount
			|| active.columnGap != rowsLayout.gap
		active.columnGap = rowsLayout.gap
		let controls = rowsLayout.controlsFrame(rtl: view.effectiveUserInterfaceLayoutDirection == .rightToLeft)
		let bar = rowsLayout.columns == nil ? safe : controls
		let height = mode.isHidden ? 0 : mode.sizeThatFits(bar.size).height
		mode.frame = CGRect(x: bar.minX, y: safe.minY, width: bar.width, height: height)
		table.frame = CGRect(x: rowFrame.minX, y: mode.frame.maxY, width: content,
							 height: max(0, view.bounds.maxY - mode.frame.maxY))
		let controlsInTable = controls.offsetBy(dx: -rowFrame.minX, dy: 0)
		layoutHeader(width: content, controls: controlsInTable)
		if resized || needsReload || needsReconfigure {
			let next = DownloadsCompletedList.lines(rows, columns: count)
			let reload = resized || needsReload || next.count != lines.count || next.indices.contains { i in
				lines[i].map(\.kind) != next[i].map(\.kind)
			}
			let previous = lines
			columns = count
			groupedColumns = groupCount
			lines = next
			needsReload = false
			needsReconfigure = false
			if reload {
				table.reloadData()
			} else {
				let changed = next.indices.filter { next[$0] != previous[$0] }.map { IndexPath(row: $0, section: 0) }
				if !changed.isEmpty { table.reconfigureRows(at: changed) }
			}
		}
		let safeBottom = max(view.safeAreaInsets.bottom, environment.bottomSafeAreaInset)
		var bottom = safeBottom + bottomClearance
		var overlayBottom = safeBottom + max(AppSpacing.m, bottomClearance)
		if !batch.isHidden {
			let batchWidth = min(controls.width, ReadableWidth.form)
			let size = batch.sizeThatFits(CGSize(width: batchWidth, height: .greatestFiniteMagnitude))
			overlayBottom += size.height
			batch.frame = CGRect(x: controls.midX - batchWidth / 2, y: view.bounds.maxY - overlayBottom,
								 width: batchWidth, height: size.height)
			bottom += size.height + AppSpacing.l
		}
		if let toast, !toast.isHidden {
			let size = toast.systemLayoutSizeFitting(CGSize(width: controls.width, height: 0),
				withHorizontalFittingPriority: .defaultHigh, verticalFittingPriority: .fittingSizeLevel)
			let gap = batch.isHidden ? 0 : AppSpacing.s
			let toastWidth = min(controls.width, size.width)
			toast.frame = CGRect(x: controls.midX - toastWidth / 2, y: view.bounds.maxY - overlayBottom - size.height - gap,
								 width: toastWidth, height: size.height)
		}
		if table.contentInset.bottom != bottom + AppSpacing.m {
			table.contentInset.bottom = bottom + AppSpacing.m
			table.verticalScrollIndicatorInsets.bottom = bottom
		}
	}

	private struct HeaderLayoutKey: Equatable {
		let width: CGFloat
		let controls: CGRect
		let hiddenMask: Int
		let rowsEmpty: Bool
		let contentSize: UIContentSizeCategory
		let headerRevision: UInt64
	}
	private var lastHeaderLayoutKey: HeaderLayoutKey?
	private var headerRevision: UInt64 = 0

	private func markHeaderDirty() {
		headerRevision &+= 1
		viewIfLoaded?.setNeedsLayout()
	}

	private func layoutHeader(width: CGFloat, controls: CGRect) {
		var hiddenMask = 0
		for (idx, child) in headerSections.enumerated() where child.isHidden {
			hiddenMask |= (1 << idx)
		}
		let key = HeaderLayoutKey(
			width: width,
			controls: controls,
			hiddenMask: hiddenMask,
			rowsEmpty: rows.isEmpty,
			contentSize: traitCollection.preferredContentSizeCategory,
			headerRevision: headerRevision
		)
		guard lastHeaderLayoutKey != key || table.tableHeaderView !== header else { return }
		lastHeaderLayoutKey = key

		var y = AppSpacing.m
		exporting.font = UIKitFeedFont.font(for: .libraryRowTitle, weight: .semibold, traitCollection: traitCollection)
		for child in headerSections where !child.isHidden {
			let fullWidth = child === active || child === libraryBar
			let childWidth = fullWidth ? width : controls.width
			let proposed = CGSize(width: childWidth, height: .greatestFiniteMagnitude)
			let height: CGFloat
			if child === exportProgress.viewIfLoaded || child === empty {
				height = max(child === empty ? 200 : 0, ceil(child.systemLayoutSizeFitting(
					CGSize(width: childWidth, height: 0), withHorizontalFittingPriority: .required,
					verticalFittingPriority: .fittingSizeLevel
				).height))
			} else {
				height = ceil(child.sizeThatFits(proposed).height)
			}
			child.frame = CGRect(x: fullWidth ? 0 : controls.minX, y: y, width: childWidth, height: height)
			let gap: CGFloat
			if child is UILabel {
				gap = AppSpacing.s
			} else if child === libraryBar {
				gap = AppSpacing.s
			} else {
				gap = AppSpacing.l
			}
			y += height + gap
		}
		// The first table line already includes the grid's vertical gap.
		let firstGap = rows.isEmpty ? 0 : DownloadsView.gridVerticalHalfGap * 2
		let size = CGSize(width: width, height: max(0, y - firstGap))
		if header.frame.size != size || table.tableHeaderView !== header {
			header.frame.size = size
			table.tableHeaderView = header
		}
	}


	func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { lines.count }

	func nativeZoomSource(for id: UUID) -> UIView? {
		guard isViewLoaded, let routeInput, case .downloads(let state) = routeInput.destination,
			  state.zoomSession.owner === self, let source = state.zoomSession.source,
			  source.id == id, table.window != nil, !table.isHidden else { return nil }
		for case let cell as DownloadsLineCell in table.visibleCells {
			guard !cell.isHidden, let card = cell.card(for: source.file),
				  !card.isHidden, card.alpha > 0, !card.bounds.isEmpty,
				  table.bounds.intersects(card.convert(card.bounds, to: table)) else { continue }
			return card
		}
		return nil
	}

	func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
		let dequeued = tableView.dequeueReusableCell(withIdentifier: DownloadsLineCell.reuseID, for: indexPath)
		guard let cell = dequeued as? DownloadsLineCell, lines.indices.contains(indexPath.row) else { return dequeued }
		let line = lines[indexPath.row]
		cell.columnGap = active.columnGap
		// A single expanded row stays in the leading pane when the fold is active.
		cell.configure(line, columns: line.first?.usesGrid == true ? columns : groupedColumns,
					   presentation: presentation, accent: accent) { [weak self] row, action, card in
			guard let self, rows.contains(row) else { return }
			onRow?(row, action, card.convert(card.bounds, to: view))
		}
		return cell
	}

	func tearDown() {
		guard !retired else { return }
		retired = true
		routeBinder.stop()
		tasksBinder.stop()
		exportBinder.stop()
		NotificationCenter.default.removeObserver(self, name: UserDefaults.didChangeNotification, object: nil)
		if let routeInput, case .downloads(let state) = routeInput.destination, state.zoomSession.owner === self {
			state.zoomSession.reset()
		}
		routeInput = nil
		routeContextID = nil
		renderedPreferences = nil
		renderedStructure = nil
		liveTasks = []
		renderPage = nil
		selection = nil
		resolveDownload = nil
		if let downloadAlert, downloadAlert.presentingViewController != nil, !downloadAlert.isBeingDismissed {
			downloadAlert.dismiss(animated: false)
		}
		exportSheet.dismiss()
		filePicker?.cancel()
		filePicker = nil
		stopMaintenance()
		maintenance = nil
		environment.onRefresh = nil
		toolbar.remove()
		toolbar.onSearch = nil
		toolbar.onAction = nil
		onRow = nil
		onDelete = nil
		batch.onPlay = nil
		batch.onDelete = nil
		mode.onChange = nil
		libraryBar.onPlayAll = nil
		libraryBar.onSelectSort = nil
		active.detach()
		exportProgress.saveToFiles = { _ in }
		guard isViewLoaded else { return }
		if exportProgress.parent != nil {
			exportProgress.willMove(toParent: nil)
			exportProgress.viewIfLoaded?.removeFromSuperview()
			exportProgress.removeFromParent()
		}
		for case let cell as DownloadsLineCell in table.visibleCells { cell.detach() }
		table.dataSource = nil
	}
}

final class DownloadsLineCell: UITableViewCell {
	static let reuseID = "downloads.line"
	private var cards: [DownloadsCompletedCard] = []
	private var boundRows: [DownloadsCompletedRow] = []
	var columnGap = DownloadsView.gridHorizontalHalfGap * 2

	func card(for file: DownloadFileSnapshot) -> DownloadsCompletedCard? {
		for (row, card) in zip(boundRows, cards) {
			if case .video(let current, nil) = row.kind, current == file { return card }
		}
		return nil
	}
	private var columns = 1
	private let spacing = DownloadsView.gridVerticalHalfGap * 2

	func configure(_ line: [DownloadsCompletedRow], columns: Int, presentation: CoverPresentation, accent: UIColor,
				   action: @escaping (DownloadsCompletedRow, DownloadsRowAction, DownloadsCompletedCard) -> Void) {
		backgroundColor = .clear
		selectionStyle = .none
		self.columns = columns
		while cards.count > line.count {
			let card = cards.removeLast()
			card.detach()
			card.removeFromSuperview()
		}
		while cards.count < line.count {
			let card = DownloadsCompletedCard()
			cards.append(card)
			contentView.addSubview(card)
		}
		boundRows = line
		for (row, card) in zip(line, cards) {
			card.configure(row, presentation: presentation, accent: accent)
			card.onAction = { [weak card] row, event in
				if let card { action(row, event, card) }
			}
		}
		setNeedsLayout()
	}

	override func systemLayoutSizeFitting(_ targetSize: CGSize, withHorizontalFittingPriority horizontal: UILayoutPriority,
										  verticalFittingPriority vertical: UILayoutPriority) -> CGSize {
		layout(width: targetSize.width, apply: false)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		_ = layout(width: contentView.bounds.width, apply: true)
	}

	private func layout(width: CGFloat, apply: Bool) -> CGSize {
		let gap = columnGap
		let column = FeedColumnPolicy.columnWidth(availableWidth: width, count: columns, spacing: gap)
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		var height: CGFloat = 0
		for (index, card) in cards.enumerated() {
			let size = card.sizeThatFits(CGSize(width: column, height: .greatestFiniteMagnitude))
			if apply {
				let x = CGFloat(rtl ? columns - 1 - index : index) * (column + gap)
				card.frame = CGRect(origin: CGPoint(x: x, y: spacing), size: size)
			}
			height = max(height, size.height)
		}
		return CGSize(width: width, height: height + spacing)
	}

	func detach() {
		boundRows.removeAll()
		cards.forEach { $0.detach() }
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		detach()
	}
}

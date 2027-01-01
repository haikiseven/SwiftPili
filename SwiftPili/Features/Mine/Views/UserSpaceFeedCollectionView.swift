import UIKit

@MainActor
final class UserSpaceFeedCollectionViewController: UIKitBaseCollectionViewController,
	UICollectionViewDataSourcePrefetching, ZoomTransitionSourceProviding {
	private let zoomRegistry = ZoomSourceRegistry<UserSpaceCellKey>()

	func zoomTransitionSourceView(for token: UUID) -> UIView? {
		zoomRegistry.resolve(token: token) { [weak self] cellKey in
			guard let self, let indexPath = dataSource?.indexPath(for: cellKey),
				  let cell = collectionView.cellForItem(at: indexPath) else { return nil }
			return (cell as? ZoomCoverCellProviding)?.zoomCoverView ?? cell.contentView
		}
	}
	private struct PaginationKey: Hashable {
		let tab: UserSpaceTab
		let subMode, count: Int
		let lastID: String?
	}

	private struct WaterfallLayoutCacheKey: Hashable {
		let id: String
		let widthBucket: Int
		let sizeCategory: UIContentSizeCategory
	}

	private var mid: Int
	private var viewModel: UserSpaceViewModel
	private var trigger: UserSpaceFeedTrigger?
	private var actions: UserSpaceFeedActions?
	private var dataSource: UICollectionViewDiffableDataSource<UserSpaceSectionKey, UserSpaceCellKey>?
	private var currentSections: [UserSpaceSectionKey] = []
	private var currentSectionItems: [UserSpaceSectionKey: [UserSpaceCellKey]] = [:]
	private var videoEntries: [String: (UIKitGridVideoCell.Model, UserSpaceVideoAction)] = [:]
	private var lastVideoEntryWidth: CGFloat = 0
	private var activeIndexByID: [String: Int] = [:]
	private var bangumiByID: [Int: BangumiFollowResult.FollowedBangumi] = [:]
	private var favoriteByID: [Int: FavoriteFolderResult.FavoriteFolder] = [:]
	private(set) var previewTasks: [Int: Task<Void, Never>] = [:]
	private var failedPreviews = Set<Int>()
	private var stalePreviews = Set<Int>()
	private var dynamicByID: [String: DynamicFeedResult.DynamicItem] = [:]
	private var dynamicSummaryByID: [String: DynamicsWaterfallSummary] = [:]
	private var waterfallFramesCache: [WaterfallLayoutCacheKey: DynamicsWaterfallMetrics.LayoutFrames] = [:]
	private var dynamicIndexByID: [String: Int] = [:]
	private var lastFilteredDynamicID: String?
	private var lastInlineTitleVisible = false
	private var isHeaderExpanded = false
	private var isUpdatingHeaderExpansion = false
	private var geometryTask: Task<Void, Never>?
	private weak var observedInteractionStore: MomentInteractionStore?
	private var likeObserverToken: UUID?

	override var layoutHorizontalInset: CGFloat {
		let width = isViewLoaded && collectionView.safeAreaLayoutGuide.layoutFrame.width > 1
			? collectionView.safeAreaLayoutGuide.layoutFrame.width
			: FeedWidth.fullContainerSeed
		return FeedColumnPolicy.horizontalMargin(for: width)
	}

	init(mid: Int, viewModel: UserSpaceViewModel) {
		self.mid = mid
		self.viewModel = viewModel
		super.init(nibName: nil, bundle: nil)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	var videoCols: Int { adaptiveColumns(.videoGrid, width: currentContentWidth) }
	var videoColWidth: CGFloat { colWidth(for: videoCols) }
	var posterCols: Int { adaptivePosters(width: currentContentWidth) }
	var posterColWidth: CGFloat { colWidth(for: posterCols) }
	var fullWidth: CGFloat { currentContentWidth + layoutHorizontalInset * 2 }
	var waterfallColumnWidth: CGFloat {
		let containerWidth = max(1, fullWidth)
		let isA11y = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
		return DynamicsWaterfallCollectionLayout.columns(
			width: containerWidth,
			division: divisionSpan,
			accessibility: isA11y
		).width
	}

	private func colWidth(for count: Int) -> CGFloat {
		FeedColumnPolicy.columnWidth(
			availableWidth: currentContentWidth, count: count, spacing: UIKitFeedLayoutMetrics.gridColumnSpacing
		)
	}

	override func makeCollectionLayout() -> UICollectionViewLayout {
		UICollectionViewCompositionalLayout { [weak self] sectionIndex, environment in
			guard let self, sectionIndex < currentSections.count else { return nil }
			let effectiveWidth = environment.container.effectiveContentSize.width
			let margin = FeedColumnPolicy.horizontalMargin(for: effectiveWidth)
			let width = max(1, effectiveWidth - margin * 2)
			let isLast = sectionIndex == currentSections.count - 1
			return makeSectionLayout(
				currentSections[sectionIndex],
				effectiveWidth: effectiveWidth,
				contentWidth: width,
				horizontalInset: margin,
				traitCollection: environment.traitCollection,
				isLast: isLast
			)
		}
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		collectionView.prefetchDataSource = self
		configureDataSource()
		applySnapshot()
	}

	override func contentWidthDidChange(from oldWidth: CGFloat, to newWidth: CGFloat) {
		let oldGrid = adaptiveColumns(.videoGrid, width: oldWidth)
		let oldPoster = adaptivePosters(width: oldWidth)
		guard oldGrid != videoCols || oldPoster != posterCols || abs(newWidth - lastReconfiguredWidth) > 1.5 else {
			return
		}
		waterfallFramesCache.removeAll(keepingCapacity: true)
		prefetchCoordinator.cancelAll()
		collectionView.collectionViewLayout.invalidateLayout()
		scheduleGeometryReconfigure()
	}

	override func traitsDidChange() {
		waterfallFramesCache.removeAll(keepingCapacity: true)
		scheduleGeometryReconfigure()
	}

	override func didEndScrolling() {
		super.didEndScrolling()
		loadVisiblePendingFavoritePreviews()
	}
	override func tearDown() {
		if let token = likeObserverToken {
			observedInteractionStore?.removeLikeObserver(token)
			likeObserverToken = nil
		}
		observedInteractionStore = nil
		geometryTask?.cancel()
		geometryTask = nil
		cancelPreviews()
		actions = nil
		super.tearDown()
	}

	func update(
		mid: Int, viewModel: UserSpaceViewModel, trigger newTrigger: UserSpaceFeedTrigger, actions: UserSpaceFeedActions
	) {
		let identityChanged = self.mid != mid || self.viewModel !== viewModel
			|| (trigger.map { $0.identity != newTrigger.identity } ?? false)
		if identityChanged {
			isHeaderExpanded = false
		}
		self.mid = mid; self.viewModel = viewModel; self.actions = actions
		let storeChanged = observedInteractionStore !== actions.interactionStore
		if storeChanged {
			if let token = likeObserverToken {
				observedInteractionStore?.removeLikeObserver(token)
				likeObserverToken = nil
			}
			observedInteractionStore = actions.interactionStore
			likeObserverToken = actions.interactionStore.addLikeObserver { [weak self] changedID in
				guard let self else { return }
				for cell in self.collectionView.visibleCells {
					if let card = cell as? UIKitDynamicWaterfallCardCell, card.displayedItemID == changedID {
						card.refreshLikeStateFromStore()
					}
				}
			}
		}
		let oldTrigger = identityChanged ? nil : trigger
		guard oldTrigger != newTrigger || storeChanged else { return }
		if oldTrigger?.generation != newTrigger.generation || oldTrigger?.favoriteRevision != newTrigger.favoriteRevision {
			cancelPreviews()
			if oldTrigger != nil || identityChanged {
				stalePreviews = Set(viewModel.favoriteFolderPreviews.keys)
			}
		}
		trigger = newTrigger
		let dynamicsChanged = storeChanged || (oldTrigger.map { newTrigger.dynamicsChanged(from: $0) } ?? true)
		rebuildCaches(previous: oldTrigger, dynamicsChanged: dynamicsChanged)
		let tabChanged = oldTrigger?.selectedTab != newTrigger.selectedTab
		let presentationChanged = oldTrigger != nil && oldTrigger?.coverPresentation != newTrigger.coverPresentation
		if tabChanged
			|| oldTrigger?.showsArticles != newTrigger.showsArticles
			|| oldTrigger?.submittedQuery != newTrigger.submittedQuery
			|| oldTrigger?.videoOrder != newTrigger.videoOrder
			|| oldTrigger?.generation != newTrigger.generation
			|| oldTrigger?.dynamicFilter != newTrigger.dynamicFilter {
			resetPaginationGate()
			prefetchCoordinator.cancelAll()
		}
		if presentationChanged {
			prefetchCoordinator.cancelAll()
		}
		guard isViewLoaded else { return }
		let themeChanged = oldTrigger?.theme != newTrigger.theme || oldTrigger?.scope != newTrigger.scope
		applySnapshot(
			previous: oldTrigger,
			dynamicsChanged: dynamicsChanged,
			reconfigureAll: identityChanged || themeChanged,
			invalidateLayout: presentationChanged
		)
	}

	private func handleToggleHeaderExpanded() {
		guard let dataSource else { return }
		isHeaderExpanded.toggle()

		if let bioPath = dataSource.indexPath(for: .profileBio),
		   let bioCell = collectionView.cellForItem(at: bioPath) as? UIKitUserSpaceBioCell {
			bioCell.setExpanded(isHeaderExpanded, animated: true)
		}

		let restingTop = restingTopContentOffsetY
		let savedOffset = collectionView.contentOffset
		let wasAtTop = abs(savedOffset.y - restingTop) < 8.0
		let targetX = savedOffset.x

		var snapshot = dataSource.snapshot()
		let hasMetadata = isHeaderExpanded && trigger?.profile.metadata != nil
		let currentlyHasMetadata = snapshot.indexOfItem(.profileMetadata) != nil

		if hasMetadata && !currentlyHasMetadata {
			if snapshot.indexOfItem(.profileBio) != nil {
				snapshot.insertItems([.profileMetadata], afterItem: .profileBio)
			}
		} else if !hasMetadata && currentlyHasMetadata {
			snapshot.deleteItems([.profileMetadata])
		}

		currentSectionItems[.profileHeader] = snapshot.itemIdentifiers(inSection: .profileHeader)
		isUpdatingHeaderExpansion = true

		let pinOffset = {
			let currentTop = self.restingTopContentOffsetY
			let targetY = wasAtTop ? currentTop : savedOffset.y
			if abs(self.collectionView.contentOffset.y - targetY) > 0.5 {
				self.collectionView.setContentOffset(CGPoint(x: targetX, y: targetY), animated: false)
			}
		}

		let shouldAnimate = !UIAccessibility.isReduceMotionEnabled
		dataSource.apply(snapshot, animatingDifferences: shouldAnimate) { [weak self] in
			MainActor.assumeIsolated {
				guard let self else { return }
				UIView.performWithoutAnimation {
					pinOffset()
				}
				self.isUpdatingHeaderExpansion = false
			}
		}
		UIView.performWithoutAnimation {
			pinOffset()
		}
	}

	override func shouldSelectItem(at indexPath: IndexPath) -> Bool {
		switch dataSource?.itemIdentifier(for: indexPath) {
		case .video, .bangumi: true
		default: false
		}
	}

	@objc(collectionView:shouldHighlightItemAtIndexPath:)
	func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
		shouldSelectItem(at: indexPath)
	}

	override func didSelectItem(at indexPath: IndexPath) {
		guard let actions, let key = dataSource?.itemIdentifier(for: indexPath) else { return }
		switch key {
		case .video(let itemID):
			switch videoEntries[itemID]?.1 {
			case .video(let target):
				if let target {
					let zoomID = zoomRegistry.register(key: key)
					actions.onSelectVideo(target.opening(from: zoomID))
				}
			case .article(let articleID): actions.onNavigate(.articleReader(articleID))
			case nil: break
			}
		case .bangumi(let seasonID):
			let zoomID = zoomRegistry.register(key: key)
			actions.onNavigate(.bangumiDetail(seasonID, zoom: RouteZoomSource(id: zoomID)))
		default: break
		}
	}

	override func willDisplayItem(at indexPath: IndexPath) {
		guard let key = dataSource?.itemIdentifier(for: indexPath) else { return }
		if case .video(let itemID) = key, viewModel.selectedTab == .video, let index = activeIndexByID[itemID] {
			let articles = viewModel.showsArticles
			guard articles ? viewModel.articlesHaveMore : viewModel.videosHaveMore else { return }
			let count = articles ? viewModel.userArticles.count : viewModel.userVideos.count
			let lastID = articles ? viewModel.userArticles.last.map { "a:\($0.id)" }
				: viewModel.userVideos.last.map { "v:\($0.aid)" }
			let pageKey = PaginationKey(tab: .video, subMode: articles ? 1 : 0, count: count, lastID: lastID)
			triggerNearEndPaginationIfNeeded(index: index, totalCount: count, key: pageKey) { [weak self] in
				Task { [weak self] in
					guard let self else { return }
					if articles { await self.viewModel.loadMoreArticles(mid: self.mid) } else {
						await self.viewModel.loadMoreVideos(mid: self.mid)
					}
				}
			}
		} else if case .dynamic(let itemID) = key, viewModel.selectedTab == .dynamic,
				  viewModel.dynamicsHasMore, let index = dynamicIndexByID[itemID] {
			let count = dynamicIndexByID.count
			let filterMode = UserSpaceDynamicFilter.allCases.firstIndex(of: viewModel.dynamicFilter) ?? 0
			let pageKey = PaginationKey(tab: .dynamic, subMode: filterMode, count: count, lastID: lastFilteredDynamicID)
			triggerNearEndPaginationIfNeeded(index: index, totalCount: count, key: pageKey, thresholdOffset: 6) {
				Task { [weak self] in
					guard let self else { return }
					await self.viewModel.loadMoreDynamics(mid: self.mid)
				}
			}
		}
	}

	override func scrollViewDidScroll(_ scrollView: UIScrollView) {
		super.scrollViewDidScroll(scrollView)
		guard !isUpdatingHeaderExpansion else { return }
		let passed = scrollView.contentOffset.y + scrollView.adjustedContentInset.top > 88
		guard passed != lastInlineTitleVisible else { return }
		lastInlineTitleVisible = passed
		Task { @MainActor [weak self] in
			guard let self, lastInlineTitleVisible == passed else { return }
			actions?.onInlineTitleChange(passed)
		}
	}

	func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
		prefetchCoordinator.prefetch(at: indexPaths, in: collectionView) { [weak self] in self?.coverRequests(for: $0) ?? [] }
	}

	func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
		prefetchCoordinator.cancelPrefetching(at: indexPaths)
	}
}

private extension UserSpaceFeedCollectionViewController {
	struct CellRegistrations {
		let profileBio: UICollectionView.CellRegistration<UIKitUserSpaceBioCell, UIKitUserSpaceBioModel>
		let profileMetadata: UICollectionView.CellRegistration<UIKitUserSpaceMetadataCell, UIKitUserSpaceMetadataModel>
		let identity: UICollectionView.CellRegistration<SpaceIdentityCell, UserSpaceProfileState>
		let stats: UICollectionView.CellRegistration<SpaceStatsCell, UserSpaceFeedTrigger>
		let submissions: UICollectionView.CellRegistration<SpaceSubmissionCell, UserSpaceFeedTrigger>
		let shelf: UICollectionView.CellRegistration<SpaceShelfHeaderCell, UserSpaceShelfKind>
		let folder: UICollectionView.CellRegistration<FavoriteFolderShelfCell, UserSpaceCellKey>
		let feedback: UICollectionView.CellRegistration<UICollectionViewCell, UserSpaceFeedbackKind>
		let dynamicFilter: UICollectionView.CellRegistration<UserSpaceDynamicFilterCell, UserSpaceDynamicFilter>
		let paginationSpinner: UICollectionView.CellRegistration<UserSpacePaginationSpinnerCell, Void>
		let videoGrid: UICollectionView.CellRegistration<UIKitGridVideoCell, UIKitGridVideoCell.Model>
		let posterGrid: UICollectionView.CellRegistration<UIKitPosterCardCell, UIKitPosterCardCell.Model>
		let dynamicCard: UICollectionView.CellRegistration<UIKitDynamicWaterfallCardCell, String>
		let skeleton: UICollectionView.CellRegistration<UIKitGridSkeletonCell, UserSpaceCellKey.SkeletonKind>
		let rowSkeleton: UICollectionView.CellRegistration<UIKitRowSkeletonCell, Int>
		let dynamicSkeleton: UICollectionView.CellRegistration<UIKitDynamicWaterfallSkeletonCell, Int>
	}

	var activePresentation: CoverPresentation {
		trigger?.coverPresentation ?? CoverPresentation(aspect: .current, display: .current)
	}

	func rebuildCaches(previous: UserSpaceFeedTrigger? = nil, dynamicsChanged: Bool = true, forceAll: Bool = false) {
		guard let activeTrigger = trigger else { return }
		let widthChanged = abs(lastVideoEntryWidth - videoColWidth) > 0.5
		if forceAll || widthChanged || activeTrigger.hasVideoEntriesDifference(from: previous) {
			videoEntries = activeTrigger.buildVideoEntries(viewModel: viewModel, colWidth: videoColWidth)
			lastVideoEntryWidth = videoColWidth
		}
		if forceAll || previous == nil
			|| activeTrigger.videoRevision != previous?.videoRevision
			|| activeTrigger.articleRevision != previous?.articleRevision
			|| activeTrigger.showsArticles != previous?.showsArticles {
			let activeIDs = viewModel.showsArticles
				? viewModel.userArticles.map { "a:\($0.id)" }
				: viewModel.userVideos.map { "v:\($0.aid)" }
			activeIndexByID = keyed(activeIDs.enumerated().map { ($0.element, $0.offset) })
		}
		if forceAll || previous == nil || activeTrigger.bangumiRevision != previous?.bangumiRevision {
			bangumiByID = keyed(viewModel.userBangumi.map { ($0.seasonId, $0) })
		}
		if forceAll || previous == nil || activeTrigger.favoriteRevision != previous?.favoriteRevision {
			favoriteByID = keyed(viewModel.userFavorites.map { ($0.id, $0) })
		}
		if forceAll || dynamicsChanged {
			var map: [String: DynamicFeedResult.DynamicItem] = [:]
			var summaries: [String: DynamicsWaterfallSummary] = [:]
			let old = keyed((previous?.dynamicFingerprints ?? []).map { ($0.interaction.stableID, $0) })
			var unchanged = Set<String>()
			for (item, fingerprint) in zip(viewModel.userDynamics, activeTrigger.dynamicFingerprints) {
				let id = fingerprint.interaction.stableID
				guard map[id] == nil else { continue }
				map[id] = item
				summaries[id] = fingerprint.summary
				if old[id] == fingerprint { unchanged.insert(id) }
			}
			waterfallFramesCache = waterfallFramesCache.filter { unchanged.contains($0.key.id) }
			dynamicByID = map
			dynamicSummaryByID = summaries
			let filteredIndices = viewModel.filteredDynamics.enumerated().map {
				(DynamicsViewModel.stableItemID($0.element), $0.offset)
			}
			dynamicIndexByID = keyed(filteredIndices)
			lastFilteredDynamicID = filteredIndices.last?.0
		}
	}

	func keyed<K: Hashable, V>(_ pairs: [(K, V)]) -> [K: V] {
		Dictionary(pairs, uniquingKeysWith: { first, _ in first })
	}

	func cancelPreviews() {
		previewTasks.values.forEach { $0.cancel() }
		previewTasks.removeAll()
		failedPreviews.removeAll()
	}

	func loadVisiblePendingFavoritePreviews() {
		guard !prefetchCoordinator.fastScroll, let dataSource else { return }
		for indexPath in collectionView.indexPathsForVisibleItems {
			guard case .favoriteFolder(let id, _) = dataSource.itemIdentifier(for: indexPath) else { continue }
			startFavoritePreviewIfNeeded(id: id)
		}
	}

	func configureFolder(_ cell: FavoriteFolderShelfCell, id: Int, divider: Bool) {
		guard let folder = favoriteByID[id], let actions else { return }
		let cached = stalePreviews.contains(id) ? nil : viewModel.favoriteFolderPreviews[id]
		let row = FavoriteFolderRowData(
			folder: folder, previews: cached ?? [], isPreviewLoaded: cached != nil,
			isPreviewFailed: failedPreviews.contains(id), isOwned: actions.isOwnProfile
		)
		cell.configure(
			row: row, containerWidth: fullWidth, coverPresentation: activePresentation,
			showsDivider: divider, showsCollectionLabel: true,
			onOpenFolder: { actions.onNavigate(.favoriteDetail(id, folder.title, isSeason: folder.isCollectedSeason)) },
			onSelectVideo: actions.onSelectVideo,
			onRetryPreview: { [weak self] in
				self?.failedPreviews.remove(id)
				self?.refreshFolder(id)
			}
		)
		startFavoritePreviewIfNeeded(id: id)
	}

	private func startFavoritePreviewIfNeeded(id: Int) {
		guard let folder = favoriteByID[id], let actions else { return }
		let cached = stalePreviews.contains(id) ? nil : viewModel.favoriteFolderPreviews[id]
		let row = FavoriteFolderRowData(
			folder: folder, previews: cached ?? [], isPreviewLoaded: cached != nil,
			isPreviewFailed: failedPreviews.contains(id), isOwned: actions.isOwnProfile
		)
		guard row.needsPreview, !prefetchCoordinator.fastScroll,
			  previewTasks[id] == nil, let identity = trigger?.identity else { return }
		let generation = viewModel.loadGeneration
		previewTasks[id] = Task { @MainActor [weak self] in
			guard !Task.isCancelled else { return }
			let loader = FavoriteFolderPreviewViewModel()
			await loader.loadIfNeeded(folderID: id, isSeason: folder.isCollectedSeason, onPreviewsLoaded: nil)
			guard let self, !Task.isCancelled else { return }
			previewTasks[id] = nil
			guard viewModel.loadGeneration == generation, favoriteByID[id] != nil,
				  identity == UserSpaceViewModel.LoadIdentity.capture(mid: mid) else { return }
			if loader.loaded && !loader.loadFailed {
				viewModel.cacheFavoritePreviews(loader.previews, for: id)
				stalePreviews.remove(id)
			} else {
				failedPreviews.insert(id)
			}
			refreshFolder(id)
		}
	}

	func refreshFolder(_ id: Int) {
		guard let dataSource else { return }
		var snapshot = dataSource.snapshot()
		let keys = [false, true].map { UserSpaceCellKey.favoriteFolder(id: id, showsDivider: $0) }
			.filter { snapshot.indexOfItem($0) != nil }
		guard !keys.isEmpty else { return }
		snapshot.reconfigureItems(keys)
		dataSource.apply(snapshot, animatingDifferences: false)
	}

	func feedbackConfiguration(_ kind: UserSpaceFeedbackKind) -> UIContentUnavailableConfiguration {
		var config = UIContentUnavailableConfiguration.empty()
		config.background = .clear()
		let spec: (String, String)
		switch kind {
		case .homeFailed, .dynamicsFailed, .videosFailed, .articlesFailed, .favoritesFailed:
			spec = (String(localized: "Load Failed"), "exclamationmark.triangle")
			config.button = .filled()
			config.button.title = String(localized: "Retry")
			config.buttonProperties.primaryAction = UIAction { [weak self] _ in
				guard let self else { return }
				Task { [viewModel, mid] in
					switch kind {
					case .homeFailed: await viewModel.retryHomeSections(mid: mid)
					case .dynamicsFailed: await viewModel.loadMoreDynamics(mid: mid)
					case .videosFailed: await viewModel.loadMoreVideos(mid: mid)
					case .articlesFailed: await viewModel.loadMoreArticles(mid: mid)
					case .favoritesFailed: await viewModel.retryFavorites(mid: mid)
					default: break
					}
				}
			}
		case .dynamicsFilterEmpty:
			spec = (String(localized: "No Matching Moments"), "line.3.horizontal.decrease.circle")
			config.secondaryText = String(localized: "None of the loaded moments match the selected filter.")
			if viewModel.dynamicsHasMore {
				config.button = .filled()
				config.button.title = String(localized: "Load More")
				config.buttonProperties.primaryAction = UIAction { [viewModel, mid] _ in
					Task { await viewModel.loadMoreDynamics(mid: mid) }
				}
			}
			config.secondaryButton = .bordered()
			config.secondaryButton.title = String(localized: "Show All")
			config.secondaryButtonProperties.primaryAction = UIAction { [viewModel] _ in viewModel.dynamicFilter = .all }
		case .homeEmpty: spec = (String(localized: "No Videos"), "sparkles.rectangle.stack")
		case .dynamicsEmpty: spec = (String(localized: "No Moments"), "text.bubble")
		case .coinsEmpty: spec = (String(localized: "No coined videos yet"), "play.rectangle")
		case .likesEmpty: spec = (String(localized: "No liked videos yet"), "play.rectangle")
		case .articlesEmpty: spec = (String(localized: "No Articles"), "doc.richtext")
		case .favoritesEmpty: spec = (String(localized: "No Favorites"), "star.slash")
		case .bangumiEmpty: spec = (String(localized: "No Anime Updates"), "play.square.stack")
		case .videosEmpty: spec = (String(localized: "No Videos"), "play.rectangle")
		case .videosSearchEmpty:
			spec = (String(localized: "No Matching Videos"), "magnifyingglass")
			if !viewModel.submittedVideoQuery.isEmpty {
				config.secondaryText = viewModel.submittedVideoQuery
			}
			config.button = .bordered()
			config.button.title = String(localized: "Clear Search")
			config.buttonProperties.primaryAction = UIAction { [viewModel, mid] _ in
				Task { await viewModel.clearVideoSearch(mid: mid) }
			}
		}
		config.text = spec.0
		config.image = UIImage(systemName: spec.1)
		return config
	}

	func configureDataSource() {
		let regs = makeCellRegistrations()
		dataSource = UICollectionViewDiffableDataSource<UserSpaceSectionKey, UserSpaceCellKey>(
			collectionView: collectionView
		) { [weak self] collection, indexPath, key in
			self?.dequeueCell(in: collection, at: indexPath, for: key, regs: regs)
		}
	}

	func makeCellRegistrations() -> CellRegistrations {
		typealias GridSk = UICollectionView.CellRegistration<UIKitGridSkeletonCell, UserSpaceCellKey.SkeletonKind>
		let profileBio = UICollectionView.CellRegistration<UIKitUserSpaceBioCell, UIKitUserSpaceBioModel> {
			[weak self] cell, _, model in
			cell.configure(model: model, animated: false) { [weak self] in
				self?.handleToggleHeaderExpanded()
			}
		}
		let profileMetadata = UICollectionView.CellRegistration<UIKitUserSpaceMetadataCell, UIKitUserSpaceMetadataModel> {
			cell, _, model in
			cell.configure(model: model)
		}
		let identity = UICollectionView.CellRegistration<SpaceIdentityCell, UserSpaceProfileState> {
			[weak self] cell, _, profile in
			guard let self, let actions else { return }
			cell.configure(profile, inset: layoutHorizontalInset, actions: actions)
		}
		let stats = UICollectionView.CellRegistration<SpaceStatsCell, UserSpaceFeedTrigger> {
			[weak self] cell, _, state in
			guard let self, let actions else { return }
			cell.configure(state, inset: layoutHorizontalInset, navigate: actions.onNavigate) { [weak self] tab in
				self?.viewModel.selectedTab = tab
			}
		}
		let submissions = UICollectionView.CellRegistration<SpaceSubmissionCell, UserSpaceFeedTrigger> {
			[weak self] cell, _, state in
			guard let self, let actions else { return }
			cell.configure(
				state,
				model: viewModel,
				openCollections: actions.onOpenCollections,
				openSearch: actions.onOpenVideoSearch
			)
		}
		let shelf = UICollectionView.CellRegistration<SpaceShelfHeaderCell, UserSpaceShelfKind> {
			[weak self] cell, _, kind in
			guard let self, let trigger else { return }
			cell.configure(kind, state: trigger) { [weak self] tab in self?.viewModel.selectedTab = tab }
		}
		let folder = UICollectionView.CellRegistration<FavoriteFolderShelfCell, UserSpaceCellKey> {
			[weak self] cell, _, key in
			guard case .favoriteFolder(let id, let divider) = key else { return }
			self?.configureFolder(cell, id: id, divider: divider)
		}
		let feedback = UICollectionView.CellRegistration<UICollectionViewCell, UserSpaceFeedbackKind> {
			[weak self] cell, _, kind in
			cell.backgroundColor = .clear
			cell.contentView.backgroundColor = .clear
			cell.contentConfiguration = nil
			cell.tintColor = .biliAccent
			cell.contentConfiguration = self?.feedbackConfiguration(kind)
		}
		let dynamicFilter = UICollectionView.CellRegistration<UserSpaceDynamicFilterCell, UserSpaceDynamicFilter> {
			[weak self] cell, _, selection in
			cell.configure(selection: selection) { [weak self] next in
				self?.actions?.onSelectDynamicFilter(next)
			}
		}
		let paginationSpinner = UICollectionView.CellRegistration<UserSpacePaginationSpinnerCell, Void> { cell, _, _ in
			cell.startAnimating()
		}
		let videoGrid = UICollectionView.CellRegistration<UIKitGridVideoCell, UIKitGridVideoCell.Model> {
			$0.configure($2) }
		let posterGrid = UICollectionView.CellRegistration<UIKitPosterCardCell, UIKitPosterCardCell.Model> {
			$0.configure($2) }
		let dynamicCard = UICollectionView.CellRegistration<UIKitDynamicWaterfallCardCell, String> {
			[weak self] cell, _, id in
			guard let self,
				  let item = dynamicByID[id],
				  let summary = dynamicSummaryByID[id] else { return }
			let colWidth = waterfallColumnWidth
			let frames = resolvedWaterfallFrames(
				id: id,
				summary: summary,
				columnWidth: colWidth,
				traits: traitCollection
			)
			cell.configure(
				item: item,
				summary: summary,
				frames: frames,
				columnWidth: colWidth,
				interactionStore: actions?.interactionStore,
				actions: makeWaterfallActions(item: item, summary: summary)
			)
		}
		let skeleton = GridSk { [weak self] cell, indexPath, kind in
			self?.configureGridSkeleton(cell, isFirst: indexPath.item == 0, kind: kind)
		}
		let rowSkeleton = UICollectionView.CellRegistration<UIKitRowSkeletonCell, Int> { [weak self] cell, _, index in
			guard let self else { return }
			let fav = String(localized: "Favorites")
			let label = index == 0 ? String(format: String(localized: "Loading %@"), fav) : nil
			cell.configure(
				style: .library, columnWidth: fullWidth,
				coverPresentation: activePresentation, accessibilityLabel: label
			)
		}
		let dynamicSkeleton = UICollectionView.CellRegistration<UIKitDynamicWaterfallSkeletonCell, Int> { cell, _, index in
			cell.configure(
				accessibilityLabel: index == 0 ? String(localized: "Loading moments") : nil
			)
		}
		return CellRegistrations(
			profileBio: profileBio,
			profileMetadata: profileMetadata,
			identity: identity, stats: stats, submissions: submissions, shelf: shelf, folder: folder, feedback: feedback,
			dynamicFilter: dynamicFilter, paginationSpinner: paginationSpinner,
			videoGrid: videoGrid, posterGrid: posterGrid, dynamicCard: dynamicCard,
			skeleton: skeleton, rowSkeleton: rowSkeleton, dynamicSkeleton: dynamicSkeleton
		)
	}

	func configureGridSkeleton(_ cell: UIKitGridSkeletonCell, isFirst: Bool, kind: UserSpaceCellKey.SkeletonKind) {
		if kind == .video {
			let label = isFirst ? String(format: String(localized: "Loading %@"), String(localized: "Videos")) : nil
			cell.configure(columnWidth: videoColWidth, coverPresentation: activePresentation, accessibilityLabel: label)
		} else if kind == .poster {
			let label = isFirst ? String(format: String(localized: "Loading %@"), String(localized: "Anime")) : nil
			cell.configurePoster(columnWidth: posterColWidth, accessibilityLabel: label)
		}
	}

	func dequeueCell(
		in collection: UICollectionView, at indexPath: IndexPath, for key: UserSpaceCellKey, regs: CellRegistrations
	) -> UICollectionViewCell? {
		guard let trigger else { return nil }
		switch key {
		case .profileIdentity:
			return collection.dequeueConfiguredReusableCell(using: regs.identity, for: indexPath, item: trigger.profile)
		case .profileStatsAndTabs:
			return collection.dequeueConfiguredReusableCell(using: regs.stats, for: indexPath, item: trigger)
		case .submissionFilter:
			return collection.dequeueConfiguredReusableCell(using: regs.submissions, for: indexPath, item: trigger)
		case .shelfHeader(let kind):
			return collection.dequeueConfiguredReusableCell(using: regs.shelf, for: indexPath, item: kind)
		case .favoriteFolder:
			return collection.dequeueConfiguredReusableCell(using: regs.folder, for: indexPath, item: key)
		case .feedback(let kind):
			return collection.dequeueConfiguredReusableCell(using: regs.feedback, for: indexPath, item: kind)
		case .profileBio:
			let bio = trigger.profile.bio
			let model = UIKitUserSpaceBioModel(isPlaceholder: bio.isPlaceholder, sign: bio.sign,
											  isExpanded: isHeaderExpanded, horizontalInset: layoutHorizontalInset,
										   isBanned: bio.isBanned, notice: bio.notice)
			return collection.dequeueConfiguredReusableCell(using: regs.profileBio, for: indexPath, item: model)
		case .profileMetadata:
			guard let metadata = trigger.profile.metadata else { return nil }
			let model = UIKitUserSpaceMetadataModel(mid: mid, summary: metadata.summary,
													horizontalInset: layoutHorizontalInset, membership: metadata.membership)
			return collection.dequeueConfiguredReusableCell(using: regs.profileMetadata, for: indexPath, item: model)
		case .video(let id):
			guard let model = videoEntries[id]?.0 else { return nil }
			return collection.dequeueConfiguredReusableCell(using: regs.videoGrid, for: indexPath, item: model)
		case .bangumi(let id):
			guard let season = bangumiByID[id] else { return nil }
			return collection.dequeueConfiguredReusableCell(
				using: regs.posterGrid, for: indexPath, item: makePosterModel(season)
			)
		case .dynamic(let id):
			guard dynamicByID[id] != nil else { return nil }
			return collection.dequeueConfiguredReusableCell(
				using: regs.dynamicCard, for: indexPath, item: id
			)
		case .dynamicFilter:
			return collection.dequeueConfiguredReusableCell(
				using: regs.dynamicFilter, for: indexPath, item: viewModel.dynamicFilter
			)
		case .paginationSpinner:
			return collection.dequeueConfiguredReusableCell(
				using: regs.paginationSpinner, for: indexPath, item: ()
			)
		case .skeleton(let kind, let index):
			return dequeueSkeletonCell(in: collection, at: indexPath, kind: kind, index: index, regs: regs)
		}
	}

	func dequeueSkeletonCell(
		in collection: UICollectionView, at indexPath: IndexPath,
		kind: UserSpaceCellKey.SkeletonKind, index: Int, regs: CellRegistrations
	) -> UICollectionViewCell {
		switch kind {
		case .row: return collection.dequeueConfiguredReusableCell(using: regs.rowSkeleton, for: indexPath, item: index)
		case .dynamic:
			return collection.dequeueConfiguredReusableCell(using: regs.dynamicSkeleton, for: indexPath, item: index)
		case .video, .poster:
			return collection.dequeueConfiguredReusableCell(using: regs.skeleton, for: indexPath, item: kind)
		}
	}

	func makePosterModel(_ season: BangumiFollowResult.FollowedBangumi) -> UIKitPosterCardCell.Model {
		let meta = [season.progressText, season.newEpShow]
			.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
		return UIKitPosterCardCell.Model(
			title: season.title ?? "", meta: meta, coverURL: season.cover ?? "", badge: nil,
			cardWidth: posterColWidth, displayMode: .fill, requestsServerCrop: true, titleRole: .cardTitle
		)
	}

	func resolvedWaterfallFrames(
		id: String,
		summary: DynamicsWaterfallSummary,
		columnWidth: CGFloat,
		traits: UITraitCollection
	) -> DynamicsWaterfallMetrics.LayoutFrames {
		let widthBucket = Int((columnWidth * 2).rounded())
		let sizeCategory = traits.preferredContentSizeCategory
		let key = WaterfallLayoutCacheKey(
			id: id,
			widthBucket: widthBucket,
			sizeCategory: sizeCategory
		)
		if let cached = waterfallFramesCache[key] {
			return cached
		}
		if let item = dynamicByID[id], let prewarmed = DynamicsWaterfallPrewarmCache.frames(
			for: item.payloadRevision, widthBucket: widthBucket, sizeCategory: sizeCategory
		) {
			waterfallFramesCache[key] = prewarmed
			return prewarmed
		}
		let computed = DynamicsWaterfallMetrics.computeLayout(
			summary: summary,
			columnWidth: columnWidth,
			traits: traits
		)
		waterfallFramesCache[key] = computed
		return computed
	}

	func makeWaterfallActions(
		item: DynamicFeedResult.DynamicItem,
		summary: DynamicsWaterfallSummary
	) -> UIKitDynamicWaterfallCardCell.Actions {
		let openPost: (() -> Void)? = summary.postID.map { postID in
			{ [weak self] in
				guard let self else { return }
				MomentDetailSeedCache.seed(item, likeState: actions?.interactionStore.likeState(for: item))
				actions?.onNavigate(.momentDetail(postID))
			}
		}
		let directMediaPlay: (() -> Void)? = switch summary.primaryTarget {
		case .video(let target):
			{ [weak self] in self?.actions?.onSelectVideo(target) }
		case .liveRoom(let roomID):
			{ [weak self] in self?.actions?.onNavigate(.liveRoom(roomID)) }
		case .article(let cvid):
			{ [weak self] in self?.actions?.onNavigate(.articleReader(cvid)) }
		case .url(let url):
			{ [weak self] in self?.actions?.onOpenURL(url) }
		case .post:
			nil
		}
		let cardTap: () -> Void = { [weak self] in
			guard let self else { return }
			if let postID = summary.postID {
				MomentDetailSeedCache.seed(item, likeState: actions?.interactionStore.likeState(for: item))
				actions?.onNavigate(.momentDetail(postID))
			} else if let directMediaPlay {
				directMediaPlay()
			} else {
				actions?.onCommentDynamic(item)
			}
		}
		let openProfile: ((Int) -> Void)? = if let authorMID = summary.authorMID, authorMID != mid {
			{ [weak self] profileMid in
				guard let self, profileMid != self.mid else { return }
				if let author = item.modules?.moduleAuthor, author.mid == profileMid {
					UserSpaceSeedCache.seedProfile(mid: profileMid, name: author.name, face: author.face)
				}
				self.actions?.onNavigate(.userSpace(profileMid))
			}
		} else {
			nil
		}
		let copyLink: (() -> Void)? = summary.postID.flatMap { MomentDetailViewModel.shareURL(for: $0) }.map { url in
			{
				UIPasteboard.general.string = url.absoluteString
				AppNoticeCenter.shared.show(String(localized: "Copied"), style: .success)
			}
		}
		let deleteAction: (() -> Void)?
		if actions?.isOwnProfile == true, summary.postID != nil, let identity = trigger?.identity {
			deleteAction = { [weak self] in self?.confirmDeletion(item, identity: identity) }
		} else {
			deleteAction = nil
		}

		return UIKitDynamicWaterfallCardCell.Actions(
			onCardTap: cardTap,
			onDirectMediaPlay: directMediaPlay,
			onOpenPost: openPost,
			onOpenProfile: openProfile,
			onRepost: { [weak self] in self?.actions?.onRepostDynamic(item) },
			onLike: { [weak self] in
				guard let self, let store = self.actions?.interactionStore else { return }
				Task { await store.toggleLike(for: item) }
			},
			onCopyLink: copyLink,
			onDelete: deleteAction
		)
	}

	func confirmDeletion(_ item: DynamicFeedResult.DynamicItem, identity: UserSpaceViewModel.LoadIdentity) {
		guard actions?.isOwnProfile == true, identity == .capture(mid: mid),
			  viewIfLoaded?.window != nil, presentedViewController == nil else { return }
		let alert = UIAlertController(
			title: String(localized: "Delete this moment?"),
			message: String(localized: "Deleted moments cannot be recovered."), preferredStyle: .actionSheet
		)
		alert.addAction(UIAlertAction(title: String(localized: "Delete"), style: .destructive) { [weak self] _ in
			Task { @MainActor [weak self] in
				guard let self, self.actions?.isOwnProfile == true, identity == .capture(mid: self.mid) else { return }
				_ = await self.viewModel.deleteDynamic(item)
			}
		})
		alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
		if let popover = alert.popoverPresentationController {
			let key = UserSpaceCellKey.dynamic(DynamicsViewModel.stableItemID(item))
			let cell = dataSource?.indexPath(for: key).flatMap { collectionView.cellForItem(at: $0) }
			popover.sourceView = collectionView
			popover.sourceRect = cell?.frame ?? collectionView.bounds
		}
		present(alert, animated: true)
	}

	func makeSectionLayout(
		_ key: UserSpaceSectionKey,
		effectiveWidth: CGFloat,
		contentWidth: CGFloat,
		horizontalInset hInset: CGFloat,
		traitCollection: UITraitCollection,
		isLast: Bool
	) -> NSCollectionLayoutSection {
		let bottom = isLast ? UIKitFeedLayoutMetrics.bottomInset : 0
		switch key {
		case .profileHeader: return layoutSection(est: 64, insetH: 0, bottom: AppSpacing.m, spacing: 0)
		case .submissionFilter: return layoutSection(est: 44, insetH: hInset, bottom: AppSpacing.s)
		case .dynamicFilter:
			let side = FeedColumnPolicy.feedMargin(for: effectiveWidth, divided: divisionSpan != nil)
			return layoutSection(est: 40, insetH: side, trailingH: side, bottom: AppSpacing.xs)
		case .shelfHeader: return layoutSection(est: 44, insetH: hInset, top: AppSpacing.xs, bottom: AppSpacing.xs)
		case .shelfVideos, .videoGrid:
			let count = max(1, adaptiveColumns(.videoGrid, width: contentWidth))
			let isA11y = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
			let gridTextHeight = UIKitGridVideoCell.captionHeight(traits: traitCollection)
			let height = max(80, ceil(activePresentation.height(forWidth: max(1, videoColWidth)) + gridTextHeight))
			return layoutSection(
				count: count, est: height, exactHeight: !isA11y, insetH: hInset,
				bottom: key == .shelfVideos ? AppSpacing.section : bottom, spacing: UIKitFeedLayoutMetrics.gridRowSpacing
			)
		case .posterGrid:
			let count = max(1, adaptivePosters(width: contentWidth))
			let isA11y = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
			let coverHeight = (max(1, posterColWidth) * 4 / 3).rounded()
			let titleFont = UIKitFeedFont.font(for: .cardTitle, weight: .semibold, traitCollection: traitCollection)
			let metaFont = UIKitFeedFont.font(for: .cardMeta, traitCollection: traitCollection)
			let height = max(80, coverHeight + 7 + ceil(titleFont.lineHeight * 2) + 3 + ceil(metaFont.lineHeight) + 2)
			return layoutSection(
				count: count, est: height, exactHeight: !isA11y, insetH: hInset, bottom: bottom, spacing: UIKitFeedLayoutMetrics.gridRowSpacing
			)
		case .shelfMoments:
			return makeDynamicWaterfallSection(
				for: key,
				effectiveWidth: effectiveWidth,
				traitCollection: traitCollection,
				top: 0,
				bottom: AppSpacing.section
			)
		case .shelfFavorites: return layoutSection(est: 180, insetH: 0, bottom: bottom)
		case .favoriteList:
			return layoutSection(est: 180, insetH: 0, top: 0, bottom: bottom, spacing: 0)
		case .dynamicWaterfall:
			return makeDynamicWaterfallSection(
				for: key,
				effectiveWidth: effectiveWidth,
				traitCollection: traitCollection,
				top: AppSpacing.xs,
				bottom: bottom
			)
		case .footer: return layoutSection(est: 80, insetH: hInset, top: AppSpacing.s, bottom: bottom)
		}
	}

	func makeDynamicWaterfallSection(
		for sectionKey: UserSpaceSectionKey,
		effectiveWidth: CGFloat,
		traitCollection: UITraitCollection,
		top: CGFloat,
		bottom: CGFloat
	) -> NSCollectionLayoutSection {
		let hInset = FeedColumnPolicy.feedMargin(for: effectiveWidth, divided: divisionSpan != nil)
		let rowSpacing = DynamicsWaterfallCollectionLayout.rowSpacing
		let isA11y = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
		let columns = DynamicsWaterfallCollectionLayout.columns(
			width: effectiveWidth,
			division: divisionSpan,
			accessibility: isA11y
		)
		let cols = columns.origins.count
		let colWidth = columns.width
		DynamicsWaterfallPrewarmCache.recordActiveMetrics(columnWidth: colWidth, traits: traitCollection)
		let keys = currentSectionItems[sectionKey] ?? []
		let skeletonHeights: [CGFloat] = [212, 258, 236, 198, 250, 224]

		var colHeights = Array(repeating: CGFloat(0), count: max(1, cols))
		var customItems: [NSCollectionLayoutGroupCustomItem] = []
		customItems.reserveCapacity(keys.count)

		for key in keys {
			let targetCol = colHeights.enumerated().min(by: { $0.element < $1.element })?.offset ?? 0
			let x = columns.origins[targetCol] - hInset
			let y = colHeights[targetCol]
			let height: CGFloat
			switch key {
			case .dynamic(let id):
				if let summary = dynamicSummaryByID[id] {
					height = resolvedWaterfallFrames(
						id: id,
						summary: summary,
						columnWidth: colWidth,
						traits: traitCollection
					).totalHeight
				} else {
					height = 220
				}
			case .skeleton(.dynamic, let index):
				height = skeletonHeights[index % skeletonHeights.count]
			default:
				height = 220
			}
			customItems.append(
				NSCollectionLayoutGroupCustomItem(
					frame: CGRect(x: x, y: y, width: colWidth, height: height)
				)
			)
			colHeights[targetCol] = y + height + rowSpacing
		}

		let totalHeight = max(1, (colHeights.max() ?? rowSpacing) - rowSpacing)
		let groupSize = NSCollectionLayoutSize(
			widthDimension: .fractionalWidth(1.0),
			heightDimension: .absolute(totalHeight)
		)
		let group = NSCollectionLayoutGroup.custom(layoutSize: groupSize) { _ in customItems }
		let section = NSCollectionLayoutSection(group: group)
		section.contentInsets = NSDirectionalEdgeInsets(
			top: top, leading: hInset, bottom: bottom, trailing: hInset
		)
		return section
	}
	func layoutSection(
		count: Int = 1, est: CGFloat, exactHeight: Bool = false, insetH: CGFloat, trailingH: CGFloat? = nil,
		top: CGFloat = 0, bottom: CGFloat = 0, spacing: CGFloat = 0
	) -> NSCollectionLayoutSection {
		let contentW = max(1, collectionView.safeAreaLayoutGuide.layoutFrame.width - insetH * 2)
		let margins = HomeFeedMargins(width: contentW, division: divisionSpan?.offsetBy(dx: -insetH, dy: 0))
		let rtl = collectionView.effectiveUserInterfaceLayoutDirection == .rightToLeft
		let splitRow = margins.divided && count >= 2 && count.isMultiple(of: 2)
		let heightDim: NSCollectionLayoutDimension = exactHeight ? .absolute(est) : .estimated(est)

		let groupSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: heightDim)
		let group: NSCollectionLayoutGroup
		if splitRow {
			let items = (0..<count).map { index in
				let colW = margins.homeColumn(width: margins.homeWidth(contentW), count: count, item: index, rtl: rtl)
				let size = NSCollectionLayoutSize(widthDimension: .absolute(max(1, colW)), heightDimension: heightDim)
				let item = NSCollectionLayoutItem(layoutSize: size)
				if index < count - 1 {
					let gap = index == count / 2 - 1 ? margins.spacing : UIKitFeedLayoutMetrics.gridColumnSpacing
					item.edgeSpacing = .init(leading: nil, top: nil, trailing: .fixed(gap), bottom: nil)
				}
				return item
			}
			group = .horizontal(layoutSize: groupSize, subitems: items)
		} else {
			let itemSize = NSCollectionLayoutSize(
				widthDimension: .fractionalWidth(1.0 / CGFloat(count)), heightDimension: heightDim
			)
			let item = NSCollectionLayoutItem(layoutSize: itemSize)
			group = count == 1
				? NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, subitems: [item])
				: NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, repeatingSubitem: item, count: count)
			if count > 1 { group.interItemSpacing = .fixed(UIKitFeedLayoutMetrics.gridColumnSpacing) }
		}
		let section = NSCollectionLayoutSection(group: group)
		section.interGroupSpacing = spacing
		let lead = splitRow ? insetH : insetH + (rtl ? margins.right : margins.left)
		let trail = splitRow ? (trailingH ?? insetH) : (trailingH ?? insetH) + (rtl ? margins.left : margins.right)
		section.contentInsets = NSDirectionalEdgeInsets(
			top: top, leading: lead, bottom: bottom, trailing: trail
		)
		return section
	}

	func applySnapshot(
		previous: UserSpaceFeedTrigger? = nil,
		dynamicsChanged: Bool = true,
		reconfigureAll: Bool = false,
		invalidateLayout: Bool = false
	) {
		guard let dataSource, let activeTrigger = trigger else { return }
		var snapshot = NSDiffableDataSourceSnapshot<UserSpaceSectionKey, UserSpaceCellKey>()
		var headerKeys: [UserSpaceCellKey] = [.profileIdentity, .profileBio]
		if isHeaderExpanded, activeTrigger.profile.metadata != nil {
			headerKeys.append(.profileMetadata)
		}
		headerKeys.append(.profileStatsAndTabs)
		snapshot.appendSections([.profileHeader])
		snapshot.appendItems(headerKeys, toSection: .profileHeader)
		var seen = Set(snapshot.itemIdentifiers)
		var sectionItems: [UserSpaceSectionKey: [UserSpaceCellKey]] = [.profileHeader: headerKeys]
		for (section, keys) in activeTrigger.buildSections(
			viewModel: viewModel, videoCols: videoCols, posterCols: posterCols
		) {
			let unique = keys.filter { seen.insert($0).inserted }
			guard !unique.isEmpty else { continue }
			snapshot.appendSections([section])
			snapshot.appendItems(unique, toSection: section)
			sectionItems[section] = unique
		}
		let existing = dataSource.snapshot()
		// A custom group owns one frame per item. Rebuild only a retained group
		// whose membership changed. Section insertion/removal is already a diff.
		let changedGroups = [UserSpaceSectionKey.shelfMoments, .dynamicWaterfall].filter { key in
			guard let before = currentSectionItems[key], let after = sectionItems[key] else { return false }
			return before != after
		}
		if !changedGroups.isEmpty { snapshot.reloadSections(changedGroups) }
		let targets = snapshot.itemIdentifiers.filter { key in
			guard existing.indexOfItem(key) != nil else { return false }
			if !changedGroups.isEmpty, let section = snapshot.sectionIdentifier(containingItem: key),
			   changedGroups.contains(section) { return false }
			guard !reconfigureAll, let previous else { return true }
			return activeTrigger.needsRefresh(key, from: previous, dynamicsChanged: dynamicsChanged)
		}
		if !targets.isEmpty { snapshot.reconfigureItems(targets) }
		let wasPlaceholderOrEmpty = !Self.containsFeedContent(currentSectionItems)
		currentSections = snapshot.sectionIdentifiers
		currentSectionItems = sectionItems
		lastReconfiguredWidth = currentContentWidth
		applyContentRevealTransitionIfNeeded(
			wasPlaceholderOrEmpty: wasPlaceholderOrEmpty,
			hasContent: Self.containsFeedContent(sectionItems)
		)
		dataSource.apply(snapshot, animatingDifferences: false)
		if invalidateLayout {
			collectionView.collectionViewLayout.invalidateLayout()
		}
	}

	static func containsFeedContent(_ sectionItems: [UserSpaceSectionKey: [UserSpaceCellKey]]) -> Bool {
		sectionItems.values.contains { keys in
			keys.contains {
				switch $0 {
				case .video, .dynamic, .bangumi, .favoriteFolder: true
				default: false
				}
			}
		}
	}

	func scheduleGeometryReconfigure() {
		geometryTask?.cancel()
		geometryTask = Task { @MainActor [weak self] in
			guard let self, !Task.isCancelled else { return }
			rebuildCaches(forceAll: true)
			applySnapshot(reconfigureAll: true)
		}
	}

	func coverRequests(for indexPath: IndexPath) -> [UIKitCoverPipeline.CoverRequest] {
		guard let key = dataSource?.itemIdentifier(for: indexPath) else { return [] }
		let scale = traitCollection.displayScale
		switch key {
		case .video(let itemID):
			guard let model = videoEntries[itemID]?.0 else { return [] }
			let box = activePresentation.size(width: max(1, videoColWidth))
			return [UIKitCoverPipeline.request(
				sources: model.sources, drawnBox: box, presentation: activePresentation, scale: scale
			)]
		case .bangumi(let seasonID):
			guard let season = bangumiByID[seasonID] else { return [] }
			let width = max(1, posterColWidth)
			let box = CGSize(width: width, height: (width * 4 / 3).rounded())
			return [UIKitCoverPipeline.request(
				urlString: season.cover ?? "", drawnBox: box, displayMode: .fill, requestsServerCrop: true, scale: scale
			)]
		case .dynamic(let itemID):
			guard let summary = dynamicSummaryByID[itemID] else { return [] }
			let colWidth = waterfallColumnWidth
			var requests: [UIKitCoverPipeline.CoverRequest] = []
			if let coverURL = summary.coverURL {
				let frames = resolvedWaterfallFrames(
					id: itemID,
					summary: summary,
					columnWidth: colWidth,
					traits: traitCollection
				)
				requests.append(UIKitCoverPipeline.request(
					urlString: coverURL,
					drawnBox: frames.coverFrame.size,
					displayMode: .fill,
					requestsServerCrop: true,
					scale: max(1, scale)
				))
			}
			if let face = summary.authorFace {
				requests.append(UIKitCoverPipeline.avatarRequest(
					urlString: face,
					pointSize: DynamicsWaterfallMetrics.avatarSize,
					scale: max(1, scale)
				))
			}
			return requests
		default: return []
		}
	}
}

// MARK: - Profile and shelf controls

@MainActor
class SpaceStackCell: UICollectionViewCell {
	let stack = UIStackView()

	override init(frame: CGRect) {
		super.init(frame: frame)
		stack.axis = .vertical
		stack.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(stack)
		NSLayoutConstraint.activate([
			stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
			stack.topAnchor.constraint(equalTo: contentView.topAnchor),
			stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
		])
		stack.isLayoutMarginsRelativeArrangement = true
		stack.directionalLayoutMargins = .zero
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func resetStack(inset: CGFloat, top: CGFloat = 0, bottom: CGFloat = 0) {
		stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
		stack.directionalLayoutMargins = .init(top: top, leading: inset, bottom: bottom, trailing: inset)
		tintColor = .biliAccent
	}

	func scrollingRow(spacing: CGFloat) -> (UIScrollView, UIStackView) {
		let scroll = UIScrollView()
		scroll.scrollsToTop = false
		scroll.showsHorizontalScrollIndicator = false
		scroll.contentInsetAdjustmentBehavior = .never
		let row = UIStackView()
		row.spacing = spacing
		row.alignment = .center
		row.translatesAutoresizingMaskIntoConstraints = false
		scroll.addSubview(row)
		let guide = scroll.contentLayoutGuide
		NSLayoutConstraint.activate([
			row.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
			row.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
			row.topAnchor.constraint(equalTo: guide.topAnchor),
			row.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
			row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
			row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
		])
		stack.addArrangedSubview(scroll)
		return (scroll, row)
	}
}

private final class SpaceIdentityCell: SpaceStackCell {
	private let image = UIImageView()
	private var request: UIKitCoverPipeline.CoverRequest?

	override func prepareForReuse() {
		super.prepareForReuse()
		UIKitCoverPipeline.cancel(on: image, activeRequest: &request)
	}

	func configure(_ profile: UserSpaceProfileState, inset: CGFloat, actions: UserSpaceFeedActions) {
		resetStack(inset: inset, top: 12, bottom: 10)
		stack.spacing = 14
		let row = UIStackView(arrangedSubviews: [avatar(profile, actions: actions)])
		let accessible = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
		row.axis = accessible ? .vertical : .horizontal
		row.alignment = accessible ? .leading : .center
		row.spacing = accessible ? AppSpacing.s : AppSpacing.l
		stack.addArrangedSubview(row)
		let details = UIStackView()
		details.axis = .vertical
		details.spacing = AppSpacing.xs
		row.addArrangedSubview(details)
		let name = UILabel()
		name.font = UIKitFeedFont.font(for: .profileTitle, weight: .bold, traitCollection: traitCollection)
		name.numberOfLines = accessible ? 0 : 2
		name.text = profile.name ?? "                 "
		name.accessibilityLabel = profile.name ?? String(localized: "Loading profile")
		name.backgroundColor = profile.name == nil ? .tertiarySystemFill : .clear
		name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		let heading = UIStackView(arrangedSubviews: [name])
		heading.alignment = .center
		heading.spacing = 5
		if let personal = profile.personalVerification {
			let seal = UIImageView(image: UIImage(systemName: "checkmark.seal.fill"))
			seal.tintColor = personal ? .systemOrange : .systemBlue
			seal.isAccessibilityElement = true
			seal.accessibilityLabel = String(localized: "Official Account")
			heading.addArrangedSubview(seal)
		}
		heading.addArrangedSubview(UIView())
		details.addArrangedSubview(heading)
		if let title = profile.officialTitle {
			let official = UILabel()
			official.font = UIKitFeedFont.font(for: .cardMeta, traitCollection: traitCollection)
			official.textColor = .secondaryLabel
			official.text = title
			official.numberOfLines = accessible ? 0 : 2
			official.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
			details.addArrangedSubview(official)
		}
		if let room = profile.liveRoomID {
			var config = UIButton.Configuration.plain()
			config.title = profile.liveTitle ?? String(localized: "Live Now")
			config.image = UIImage(systemName: "dot.radiowaves.left.and.right")
			config.imagePadding = 4
			config.buttonSize = .mini
			config.contentInsets = .zero
			config.titleLineBreakMode = accessible ? .byWordWrapping : .byTruncatingTail
			let live = UIButton(configuration: config, primaryAction: UIAction { _ in actions.onNavigate(.liveRoom(room)) })
			live.contentHorizontalAlignment = .leading
			live.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
			details.addArrangedSubview(live)
		}
		if profile.showsControls && !profile.blocked {
			let config = FollowButtonStyle(following: profile.following, traits: traitCollection).configuration
			let follow = ContentActionButton(configuration: config, primaryAction: UIAction { _ in actions.onToggleFollow() })
			follow.setContentCompressionResistancePriority(.required, for: .horizontal)
			follow.setContentHuggingPriority(.required, for: .horizontal)
			follow.isEnabled = !profile.followingBusy
			if accessible {
				stack.addArrangedSubview(follow)
			} else {
				row.addArrangedSubview(follow)
			}
		}
		if profile.showsControls && profile.blocked {
			banner(String(localized: "In your Bilibili account blacklist"), icon: "hand.raised.fill",
				   title: String(localized: "Remove from Bilibili Blacklist"), color: .systemRed,
				   enabled: !profile.blockingBusy, action: actions.onUnblock)
		}
		if profile.locallyBlocked {
			banner(String(localized: "Locally blocked on this device"), icon: "person.slash.fill",
				   title: String(localized: "Unblock Locally"), color: .systemOrange,
				   enabled: true, action: actions.onUnblockLocally)
		}
	}

	private func banner(_ text: String, icon: String, title: String, color: UIColor, enabled: Bool,
						action: @escaping () -> Void) {
		let label = UILabel()
		label.text = text
		label.numberOfLines = 0
		label.textColor = color
		label.font = .preferredFont(forTextStyle: .footnote)
		var config = UIButton.Configuration.gray()
		config.buttonSize = .small
		config.cornerStyle = .capsule
		config.title = title
		let button = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
		button.isEnabled = enabled
		let row = UIStackView(arrangedSubviews: [UIImageView(image: UIImage(systemName: icon)), label, button])
		row.tintColor = color
		row.isLayoutMarginsRelativeArrangement = true
		row.directionalLayoutMargins = .init(top: AppSpacing.xs, leading: AppSpacing.m,
											 bottom: AppSpacing.xs, trailing: AppSpacing.m)
		row.backgroundColor = color.withAlphaComponent(0.08)
		row.layer.cornerRadius = AppRadius.card
		row.layer.borderWidth = UIKitFeedLayoutMetrics.hairlineWidth
		row.layer.borderColor = color.withAlphaComponent(0.20).cgColor
		row.spacing = 8
		row.alignment = .center
		if traitCollection.preferredContentSizeCategory.isAccessibilityCategory { row.axis = .vertical }
		stack.addArrangedSubview(row)
	}

	private func avatar(_ profile: UserSpaceProfileState, actions: UserSpaceFeedActions) -> UIButton {
		let size: CGFloat = traitCollection.horizontalSizeClass == .regular ? 80 : 72
		let button = UIButton(type: .custom)
		button.widthAnchor.constraint(equalToConstant: size).isActive = true
		button.heightAnchor.constraint(equalToConstant: size).isActive = true
		image.frame = CGRect(x: 0, y: 0, width: size, height: size)
		image.layer.cornerRadius = size / 2
		image.clipsToBounds = true
		image.contentMode = .scaleAspectFill
		image.layer.borderWidth = profile.liveRoomID == nil ? 1 : 2.5
		image.layer.borderColor = UIColor.biliAccent.withAlphaComponent(profile.liveRoomID == nil ? 0.24 : 1).cgColor
		image.tintColor = .tertiaryLabel
		button.addSubview(image)
		UIKitCoverPipeline.apply(
			to: image, request: UIKitCoverPipeline.avatarRequest(urlString: profile.face, pointSize: size,
																 scale: traitCollection.displayScale),
			activeRequest: &request, placeholderImage: UIImage(systemName: "person.crop.circle.fill")
		)
		var menu: [UIAction] = []
		if let room = profile.liveRoomID {
			let badge = UILabel()
			badge.text = " LIVE "
			badge.font = .systemFont(ofSize: 10, weight: .bold)
			badge.backgroundColor = .biliAccent
			badge.textColor = .white
			badge.layer.cornerRadius = 4
			badge.clipsToBounds = true
			badge.sizeToFit()
			badge.center = CGPoint(x: size / 2, y: size - 3)
			button.addSubview(badge)
			menu.append(UIAction(title: String(localized: "Live Now"), image: UIImage(systemName: "dot.radiowaves.left.and.right")) {
				_ in actions.onNavigate(.liveRoom(room))
			})
		}
		if let face = profile.face, let url = URL(string: face.httpsURL) {
			menu.append(UIAction(title: String(localized: "Preview"), image: UIImage(systemName: "photo")) { _ in
				actions.onPreviewImages(ImagePreviewItem(urls: [url], index: 0))
			})
			button.menu = UIMenu(children: menu)
		}
		if let primary = menu.last {
			button.addAction(primary, for: .touchUpInside)
			button.accessibilityLabel = profile.name ?? primary.title
		} else {
			button.isAccessibilityElement = false
		}
		return button
	}
}

final class SpaceStatistic: UIControl {
	private let labels = UIStackView()

	init(title: String, value: String, traits: UITraitCollection) {
		super.init(frame: .zero)
		let number = UILabel()
		number.text = value
		number.font = UIKitFeedFont.systemFont(textStyle: .title3, weight: .bold, monospacedDigit: true,
											  traitCollection: traits)
		let caption = UILabel()
		caption.text = title
		caption.textColor = .secondaryLabel
		caption.font = UIKitFeedFont.font(for: .cardMeta, traitCollection: traits)
		labels.axis = .vertical
		labels.alignment = .leading
		labels.spacing = 2
		labels.isUserInteractionEnabled = false
		labels.addArrangedSubview(number)
		labels.addArrangedSubview(caption)
		labels.translatesAutoresizingMaskIntoConstraints = false
		addSubview(labels)
		NSLayoutConstraint.activate([
			labels.leadingAnchor.constraint(equalTo: leadingAnchor),
			labels.centerYAnchor.constraint(equalTo: centerYAnchor),
		])
		isAccessibilityElement = true
		accessibilityLabel = title
		accessibilityValue = value
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override var intrinsicContentSize: CGSize {
		let size = labels.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
		return CGSize(width: max(44, ceil(size.width)), height: max(44, ceil(size.height)))
	}

	override var isHighlighted: Bool {
		didSet { labels.alpha = isHighlighted ? 0.55 : 1 }
	}
}

enum SpaceStatsLayout {
	static func spacing(available: CGFloat, widths: [CGFloat]) -> CGFloat {
		let room = available - widths.reduce(0, +)
		let gaps = CGFloat(max(0, widths.count - 1))
		if room >= gaps * 28 { return 28 }
		return room >= gaps * 22 ? 22 : 16
	}
}

struct SpaceTabViewport: Equatable {
	let mid: Int
	let tabs: [UserSpaceTab]
	let selection: UserSpaceTab
	let width: CGFloat
	let contentWidth: CGFloat
	let selectedFrame: CGRect

	func restoredOffset(from previous: Self?, offset: CGFloat) -> CGFloat? {
		guard self == previous else { return nil }
		return min(max(0, offset), max(0, contentWidth - width))
	}
}

private final class SpaceStatsCell: SpaceStackCell {
	private struct Content: Equatable {
		let mid: Int
		let stats: [Int?]
		let loading: Bool
		let tabs: [UserSpaceTab]
		let inset: CGFloat
		let textSize: UIContentSizeCategory
	}
	private var content: Content?
	private var navigate: ((Route) -> Void)?
	private var select: ((UserSpaceTab) -> Void)?
	private var buttons: [UserSpaceTab: UIButton] = [:]
	private let indicator: UIView = {
		let line = UIView()
		line.isUserInteractionEnabled = false
		line.backgroundColor = .biliAccent
		line.layer.cornerRadius = 1.25
		line.translatesAutoresizingMaskIntoConstraints = false
		NSLayoutConstraint.activate([
			line.widthAnchor.constraint(equalToConstant: 20),
			line.heightAnchor.constraint(equalToConstant: 2.5),
		])
		return line
	}()
	private weak var statsRow: UIStackView?
	private weak var tabScroll: UIScrollView?
	private weak var selectedButton: UIButton?
	private var selection: (mid: Int, tabs: [UserSpaceTab], tab: UserSpaceTab)?
	private var viewport: SpaceTabViewport?
	private var savedOffset: CGFloat?

	override func prepareForReuse() {
		super.prepareForReuse()
		content = nil
		navigate = nil
		select = nil
		buttons.removeAll(keepingCapacity: true)
		selection = nil
		viewport = nil
		savedOffset = nil
	}

	func configure(_ state: UserSpaceFeedTrigger, inset: CGFloat, navigate: @escaping (Route) -> Void,
				   select: @escaping (UserSpaceTab) -> Void) {
		self.navigate = navigate
		self.select = select
		let profile = state.profile
		let next = Content(mid: profile.mid, stats: profile.stats, loading: profile.loadingStats,
						   tabs: profile.tabs, inset: inset, textSize: traitCollection.preferredContentSizeCategory)
		if content == next {
			if selection?.tab != state.selectedTab { updateSelection(state.selectedTab) }
			return
		}
		content = next
		buttons.removeAll(keepingCapacity: true)
		if viewport != nil, savedOffset == nil { savedOffset = tabScroll?.contentOffset.x }
		selectedButton = nil
		selection = (state.profile.mid, state.profile.tabs, state.selectedTab)
		resetStack(inset: inset, top: 4)
		stack.spacing = AppSpacing.m
		let (_, stats) = scrollingRow(spacing: 22)
		statsRow = stats
		let titles = [String(localized: "FollowingStat"), String(localized: "Followers"),
					  String(localized: "Total Likes"), String(localized: "Views")]
		for (index, count) in profile.stats.enumerated() {
			if index == 3 && (count ?? 0) <= 0 { continue }
			let value = count == nil && profile.loadingStats ? "..." : FormatUtils.viewCount(count ?? 0)
			let stat = SpaceStatistic(title: titles[index], value: value, traits: traitCollection)
			if index < 2 {
				stat.accessibilityTraits = .button
				stat.addAction(UIAction { [weak self, mid = profile.mid] _ in
					self?.navigate?(index == 0 ? .following(mid: mid) : .followers(mid: mid))
				}, for: .touchUpInside)
			} else {
				stat.isUserInteractionEnabled = false
				stat.accessibilityTraits = .staticText
			}
			stats.addArrangedSubview(stat)
		}
		let (scroll, tabs) = scrollingRow(spacing: 20)
		tabScroll = scroll
		for tab in profile.tabs {
			let button = UIButton(type: .system)
			buttons[tab] = button
			button.setTitle(NSLocalizedString(tab.rawValue, comment: ""), for: .normal)
			button.addAction(UIAction { [weak self] _ in
				guard let self, selection?.tab != tab else { return }
				UISelectionFeedbackGenerator().selectionChanged()
				self.select?(tab)
			}, for: .touchUpInside)
			tabs.addArrangedSubview(button)
			button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
		}
		updateSelection(state.selectedTab)
	}

	private func updateSelection(_ selected: UserSpaceTab) {
		selection?.tab = selected
		indicator.removeFromSuperview()
		selectedButton = buttons[selected]
		for (tab, button) in buttons {
			let active = tab == selected
			button.setTitleColor(active ? .label : .secondaryLabel, for: .normal)
			button.titleLabel?.font = UIKitFeedFont.systemFont(textStyle: .subheadline,
				weight: active ? .bold : .regular, traitCollection: traitCollection)
			if active { button.accessibilityTraits.insert(.selected) }
			else { button.accessibilityTraits.remove(.selected) }
		}
		if let button = selectedButton {
			button.addSubview(indicator)
			NSLayoutConstraint.activate([
				indicator.bottomAnchor.constraint(equalTo: button.bottomAnchor),
				indicator.centerXAnchor.constraint(equalTo: button.centerXAnchor),
			])
		}
		setNeedsLayout()
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		if statsRow?.superview?.bounds.width == 0 {
			stack.setNeedsLayout()
			stack.layoutIfNeeded()
		}
		if let row = statsRow, let scroll = row.superview, scroll.bounds.width > 0 {
			let widths = row.arrangedSubviews.map { max(44, $0.intrinsicContentSize.width) }
			let spacing = SpaceStatsLayout.spacing(available: scroll.bounds.width, widths: widths)
			if row.spacing != spacing { row.spacing = spacing }
		}
		guard let scroll = tabScroll, let button = selectedButton, let selection, scroll.bounds.width > 0 else { return }
		if scroll.contentSize.width == 0 {
			scroll.layoutIfNeeded()
		}
		let frame = button.convert(button.bounds, to: scroll)
		guard frame.width > 0, scroll.contentSize.width > 0 else { return }
		let next = SpaceTabViewport(mid: selection.mid, tabs: selection.tabs, selection: selection.tab,
									width: scroll.bounds.width, contentWidth: scroll.contentSize.width, selectedFrame: frame)
		guard next != viewport || savedOffset != nil else { return }
		let restored = savedOffset.flatMap { next.restoredOffset(from: viewport, offset: $0) }
		viewport = next
		savedOffset = nil
		if let restored {
			scroll.setContentOffset(CGPoint(x: restored, y: 0), animated: false)
		} else {
			scroll.scrollRectToVisible(frame.insetBy(dx: -8, dy: 0), animated: false)
		}
	}
}

private final class SpaceShelfHeaderCell: SpaceStackCell {
	private let titleLabel = UILabel()
	private let chevronView = UIImageView()
	private let numberLabel = UILabel()
	private var didBuildRow = false
	private var onSelect: (() -> Void)?

	func configure(_ kind: UserSpaceShelfKind, state: UserSpaceFeedTrigger, select: @escaping (UserSpaceTab) -> Void) {
		let tab: UserSpaceTab
		let count: Int
		switch kind {
		case .submissions: (tab, count) = (.video, state.submissionCount)
		case .moments: (tab, count) = (.dynamic, 0)
		case .favorites: (tab, count) = (.favorite, state.favoriteCount)
		}
		onSelect = { select(tab) }
		if !didBuildRow {
			didBuildRow = true
			resetStack(inset: 0)
			titleLabel.adjustsFontForContentSizeCategory = true
			titleLabel.numberOfLines = 0
			numberLabel.textColor = .secondaryLabel
			let row = UIStackView(arrangedSubviews: [titleLabel, chevronView, UIView(), numberLabel])
			row.alignment = .center
			row.spacing = 6
			row.isUserInteractionEnabled = false
			let control = UIControl()
			control.addAction(UIAction { [weak self] _ in self?.onSelect?() }, for: .touchUpInside)
			control.isAccessibilityElement = true
			control.accessibilityTraits = .button
			row.translatesAutoresizingMaskIntoConstraints = false
			control.addSubview(row)
			NSLayoutConstraint.activate([
				row.leadingAnchor.constraint(equalTo: control.leadingAnchor),
				row.trailingAnchor.constraint(equalTo: control.trailingAnchor),
				row.topAnchor.constraint(equalTo: control.topAnchor),
				row.bottomAnchor.constraint(equalTo: control.bottomAnchor),
				control.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
			])
			stack.addArrangedSubview(control)
		}
		titleLabel.text = NSLocalizedString(tab.rawValue, comment: "")
		titleLabel.font = UIKitFeedFont.font(for: .sectionTitle, traitCollection: traitCollection)
		chevronView.image = UIImage(
			systemName: "chevron.right",
			withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote)
		)
		chevronView.tintColor = .tertiaryLabel
		numberLabel.font = UIKitFeedFont.font(for: .cardMeta, monospacedDigit: true, traitCollection: traitCollection)
		numberLabel.text = count > 0 ? FormatUtils.viewCount(count) : nil
		if let control = stack.arrangedSubviews.first {
			control.accessibilityLabel = titleLabel.text
			control.accessibilityValue = numberLabel.text
		}
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		onSelect = nil
	}
}

final class SpaceSubmissionCell: SpaceStackCell {
	private let videos = UIButton(type: .system)
	private let articles = UIButton(type: .system)
	private let collections = UIButton(type: .system)
	private let orderButton = UIButton(type: .system)
	private let searchButton = UIButton(type: .system)
	private weak var model: UserSpaceViewModel?
	private var openCollections: (() -> Void)?
	private var openSearch: (() -> Void)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		let (scroll, row) = scrollingRow(spacing: 12)
		row.widthAnchor.constraint(greaterThanOrEqualTo: scroll.frameLayoutGuide.widthAnchor).isActive = true
		let divider = UIView()
		divider.backgroundColor = AppDivider.standard.color
		AppDivider.constraint(for: divider, vertical: true).isActive = true
		divider.heightAnchor.constraint(equalToConstant: 11).isActive = true
		let spacer = UIView()
		spacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
		spacer.setContentCompressionResistancePriority(.fittingSizeLevel, for: .horizontal)
		for view in [videos, divider, articles, spacer, collections, orderButton, searchButton] {
			row.addArrangedSubview(view)
		}
		for button in [videos, articles, collections, orderButton, searchButton] {
			button.setContentHuggingPriority(.required, for: .horizontal)
			button.setContentCompressionResistancePriority(UILayoutPriority(999), for: .horizontal)
			button.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
		}
		videos.addAction(UIAction { [weak self] _ in self?.select(articles: false) }, for: .touchUpInside)
		articles.addAction(UIAction { [weak self] _ in self?.select(articles: true) }, for: .touchUpInside)
		collections.addAction(UIAction { [weak self] _ in self?.openCollections?() }, for: .touchUpInside)
		orderButton.showsMenuAsPrimaryAction = true
		searchButton.addAction(UIAction { [weak self] _ in self?.openSearch?() }, for: .touchUpInside)
		searchButton.accessibilityIdentifier = "userSpace.videoSearchToggle"
		searchButton.accessibilityLabel = String(localized: "Search creator's videos")
	}

	func configure(
		_ state: UserSpaceFeedTrigger,
		model: UserSpaceViewModel,
		openCollections: @escaping () -> Void,
		openSearch: @escaping () -> Void
	) {
		let identity = state.identity
		self.model = model
		self.openCollections = openCollections
		self.openSearch = openSearch
		tintColor = .biliAccent
		let isArticle = state.showsArticles
		configureButton(videos, String(localized: "Videos"), active: !isArticle)
		configureButton(articles, String(localized: "Articles"), active: isArticle)
		let title = String(localized: "Collections")
		configureButton(collections, state.collectionCount > 0 ? "\(title) \(state.collectionCount)" : title,
						icon: "rectangle.stack.badge.play")
		configureButton(orderButton, state.videoOrder.label, icon: "arrow.up.arrow.down", active: state.videoOrder != .pubdate)
		orderButton.menu = UIMenu(children: UserSpaceVideoOrder.allCases.map { order in
			UIAction(title: order.label, image: UIImage(systemName: order.systemImage),
					 state: order == state.videoOrder ? .on : .off) { [weak model] _ in
				guard let model, model.videoOrder != order else { return }
				Task { await model.updateVideoOrder(order, mid: identity.mid) }
			}
		})
		for button in [collections, orderButton, searchButton] { button.isHidden = isArticle }
		var searchConfig = UIButton.Configuration.plain()
		let font = UIKitFeedFont.systemFont(textStyle: .footnote, weight: .medium, traitCollection: traitCollection)
		let hasQuery = !state.submittedQuery.isEmpty
		searchConfig.image = UIImage(
			systemName: "magnifyingglass",
			withConfiguration: UIImage.SymbolConfiguration(font: font)
		)
		searchConfig.contentInsets = .init(top: 4, leading: 6, bottom: 4, trailing: 4)
		searchConfig.baseForegroundColor = hasQuery ? .biliAccent : .secondaryLabel
		searchButton.configuration = searchConfig
	}

	private func configureButton(_ button: UIButton, _ title: String, icon: String? = nil, active: Bool = false) {
		var config = UIButton.Configuration.plain()
		let font = UIKitFeedFont.systemFont(textStyle: .footnote, weight: active ? .semibold : .regular,
										   traitCollection: traitCollection)
		config.attributedTitle = AttributedString(title, attributes: AttributeContainer([.font: font]))
		config.image = icon.flatMap { UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(font: font)) }
		config.imagePadding = 4
		config.contentInsets = .zero
		config.baseForegroundColor = active ? .biliAccent : .secondaryLabel
		button.configuration = config
		if active { button.accessibilityTraits.insert(.selected) } else { button.accessibilityTraits.remove(.selected) }
	}

	private func select(articles: Bool) {
		guard let model, model.showsArticles != articles else { return }
		UISelectionFeedbackGenerator().selectionChanged()
		model.showsArticles = articles
	}
}

@MainActor
private final class UserSpaceDynamicFilterCell: UICollectionViewCell {
	private let menuButton = UIButton(type: .system)
	private var heightConstraint: NSLayoutConstraint!

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		menuButton.translatesAutoresizingMaskIntoConstraints = false
		menuButton.showsMenuAsPrimaryAction = true
		menuButton.contentHorizontalAlignment = .leading
		contentView.addSubview(menuButton)
		heightConstraint = menuButton.heightAnchor.constraint(equalToConstant: 44)
		heightConstraint.priority = UILayoutPriority(999)
		NSLayoutConstraint.activate([
			menuButton.topAnchor.constraint(equalTo: contentView.topAnchor),
			menuButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			menuButton.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor),
			menuButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
			heightConstraint,
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func configure(selection: UserSpaceDynamicFilter, onSelect: @escaping (UserSpaceDynamicFilter) -> Void) {
		let isFiltered = selection != .all
		let font = UIKitFeedFont.systemFont(
			textStyle: .footnote,
			weight: isFiltered ? .semibold : .medium,
			traitCollection: traitCollection
		)
		var config = UIButton.Configuration.plain()
		config.attributedTitle = AttributedString(selection.title, attributes: AttributeContainer([.font: font]))
		config.image = UIImage(
			systemName: "chevron.down",
			withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
		)
		config.imagePlacement = .trailing
		config.imagePadding = 5
		config.baseForegroundColor = isFiltered ? UIColor.biliAccent : .secondaryLabel
		config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 2, bottom: 6, trailing: 8)
		menuButton.configuration = config
		menuButton.menu = UIMenu(children: UserSpaceDynamicFilter.allCases.map { filter in
			UIAction(
				title: filter.title,
				state: filter == selection ? .on : .off
			) { _ in
				guard filter != selection else { return }
				onSelect(filter)
			}
		})
		heightConstraint.constant = max(44, ceil(font.lineHeight) + AppSpacing.s * 2)
	}
}

@MainActor
private final class UserSpacePaginationSpinnerCell: UICollectionViewCell {
	private let spinner = UIActivityIndicatorView(style: .medium)

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		spinner.translatesAutoresizingMaskIntoConstraints = false
		spinner.hidesWhenStopped = false
		contentView.addSubview(spinner)
		NSLayoutConstraint.activate([
			spinner.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
			spinner.topAnchor.constraint(equalTo: contentView.topAnchor, constant: AppSpacing.l),
			spinner.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -AppSpacing.l),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func prepareForReuse() {
		super.prepareForReuse()
		spinner.stopAnimating()
	}

	func startAnimating() {
		spinner.startAnimating()
	}
}

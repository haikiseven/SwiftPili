import UIKit

@MainActor
final class MyBangumiPageController: UIViewController, UIKitCollectionControllable, UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching, ZoomTransitionSourceProviding {
	private let zoomRegistry = ZoomSourceRegistry<Int>()

	func zoomTransitionSourceView(for token: UUID) -> UIView? {
		zoomRegistry.resolve(token: token) { [weak self] seasonID in
			guard let self, let row = rows.firstIndex(where: { $0.seasonId == seasonID }),
				  let cell = grid.cellForItem(at: IndexPath(row: row, section: 0)) else { return nil }
			return (cell as? ZoomCoverCellProviding)?.zoomCoverView ?? cell.contentView
		}
	}
	private let model: MyBangumiViewModel
	private let jump: BangumiEpisodeJumpRequest
	private let navigate: (Route) -> Void
	private let categories = PillBarView<BangumiFollowCategory>()
	private lazy var categoryHeight = categories.heightAnchor.constraint(equalToConstant: 44)
	private let filters = PillBarView<MyBangumiStatusFilter>()
	private lazy var filterHeight = filters.heightAnchor.constraint(equalToConstant: 44)
	private lazy var grid = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
	private let refresh = UIRefreshControl()
	private let feedback = UIContentUnavailableView(configuration: UIContentUnavailableConfiguration.loading())
	private var displayedFooter: MineFeedFooterState = .none
	private var pendingFooterInvalidation = false
	private let prefetchCoordinator = UIKitPrefetchCoordinator()
	private var rows: [MyBangumiViewModel.Item] = []
	private(set) var loadTask: Task<Void, Never>?
	private var closed = false
	private var deferRender = false
	private var pendingRender = false
	private var bottomInset: CGFloat = 0

	init(model: MyBangumiViewModel, jump: BangumiEpisodeJumpRequest = .shared, navigate: @escaping (Route) -> Void) {
		self.model = model
		self.jump = jump
		self.navigate = navigate
		super.init(nibName: nil, bundle: nil)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .systemBackground
		categories.accessibilityLabel = String(localized: "Category")
		view.trackDivisionLayout()
		grid.backgroundColor = .clear
		grid.alwaysBounceVertical = true
		grid.allowsSelection = false
		grid.contentInsetAdjustmentBehavior = .never
		if #available(iOS 26.0, *) { grid.topEdgeEffect.isHidden = true }
		grid.register(MyBangumiCell.self, forCellWithReuseIdentifier: MyBangumiCell.reuseID)
		grid.register(MineFeedFooterView.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionFooter,
					   withReuseIdentifier: "footer")
		grid.dataSource = self
		grid.delegate = self
		grid.prefetchDataSource = self
		refresh.addAction(UIAction { [weak self] _ in self?.reload(force: true) }, for: .valueChanged)
		grid.refreshControl = refresh
		for child in [categories, filters, grid, feedback] {
			child.translatesAutoresizingMaskIntoConstraints = false
			view.addSubview(child)
		}
		let safe = view.safeAreaLayoutGuide
		NSLayoutConstraint.activate([
			categories.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
			categories.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
			categories.topAnchor.constraint(equalTo: safe.topAnchor),
			categoryHeight,
			filters.topAnchor.constraint(equalTo: categories.bottomAnchor),
			filters.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
			filters.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
			filterHeight,
			grid.topAnchor.constraint(equalTo: filters.bottomAnchor),
			grid.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
			grid.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
			grid.bottomAnchor.constraint(equalTo: view.bottomAnchor),
			feedback.topAnchor.constraint(equalTo: grid.topAnchor),
			feedback.leadingAnchor.constraint(equalTo: grid.leadingAnchor),
			feedback.trailingAnchor.constraint(equalTo: grid.trailingAnchor),
			feedback.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
		])
		model.onChange = { [weak self] in self?.render() }
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self]) {
			(page: MyBangumiPageController, _) in
			page.configureFilters()
			page.grid.collectionViewLayout.invalidateLayout()
			page.grid.reconfigureItems(at: page.grid.indexPathsForVisibleItems)
		}
		configureFilters()
		setContentScrollView(grid, for: .bottom)
		render()
	}

	override func didMove(toParent parent: UIViewController?) {
		super.didMove(toParent: parent)
		if parent != nil, isViewLoaded { bindBottomScrollView(grid) }
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		deferRender = animated && transitionCoordinator != nil
		if loadTask == nil { reload(force: false) }
	}

	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
		deferRender = true
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		deferRender = false
		if pendingRender { render() }
	}

	private func makeLayout() -> UICollectionViewLayout {
		UICollectionViewCompositionalLayout { [weak self] _, environment in
			guard let self else { return nil }
			let width = environment.container.effectiveContentSize.width
			let inset = FeedColumnPolicy.feedMargin(for: width, divided: view.activeVerticalDivision != nil)
			let available = max(1, width - 2 * inset)
			let margins = HomeFeedMargins(in: grid, width: available, inset: inset)
			let group = margins.posterGroup(contentWidth: margins.contentWidth(available),
											traitCollection: environment.traitCollection)
			let section = NSCollectionLayoutSection(group: group)
			let rtl = grid.effectiveUserInterfaceLayoutDirection == .rightToLeft
			section.interGroupSpacing = UIKitFeedLayoutMetrics.gridRowSpacing
			section.contentInsets = .init(top: UIKitFeedLayoutMetrics.topInset,
				leading: inset + (rtl ? margins.right : margins.left), bottom: UIKitFeedLayoutMetrics.bottomInset,
				trailing: inset + (rtl ? margins.left : margins.right))
			if displayedFooter != .none {
				section.boundarySupplementaryItems = [
					.init(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(76)),
						  elementKind: UICollectionView.elementKindSectionFooter, alignment: .bottom)
				]
			}
			return section
		}
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		let inset = max(bottomInset, view.safeAreaInsets.bottom)
		if grid.contentInset.bottom != inset + 2 {
			grid.contentInset.bottom = inset + 2
			grid.verticalScrollIndicatorInsets.bottom = inset
		}
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		bottomInset = environment.bottomSafeAreaInset
		prefetchCoordinator.sceneID = environment.sceneID
		prefetchCoordinator.isActive = environment.isActive && environment.isTabSelected
		grid.scrollsToTop = environment.isActive && environment.isTabSelected
		viewIfLoaded?.setNeedsLayout()
	}

	func tearDown() {
		closed = true
		pendingFooterInvalidation = false
		prefetchCoordinator.isActive = false
		loadTask?.cancel()
		loadTask = nil
		model.onChange = nil
		refresh.endRefreshing()
		grid.prefetchDataSource = nil
		grid.delegate = nil
		grid.dataSource = nil
	}

	private func configureFilters() {
		categories.configureLibraryTabs(
			entries: BangumiFollowCategory.allCases.map { .init(id: $0, title: $0.label) },
			selection: model.category
		) { [weak self] category in
			guard let self else { return }
			select(category: category, filter: model.statusFilter)
		}
		categoryHeight.constant = categories.libraryHeight(in: traitCollection)
		filters.configureLibraryTabs(
			entries: MyBangumiStatusFilter.allCases.map { .init(id: $0, title: $0.label) },
			selection: model.statusFilter
		) { [weak self] filter in
			guard let self, filter != model.statusFilter else { return }
			UISelectionFeedbackGenerator().selectionChanged()
			select(category: model.category, filter: filter)
		}
		filterHeight.constant = filters.libraryHeight(in: traitCollection)
	}

	func select(category: BangumiFollowCategory, filter: MyBangumiStatusFilter) {
		guard !closed, model.isCurrent(), category != model.category || filter != model.statusFilter else { return }
		model.select(category: category, filter: filter)
		configureFilters()
		refresh.endRefreshing()
		grid.setContentOffset(CGPoint(x: 0, y: -grid.contentInset.top), animated: false)
		reload(force: true)
	}

	private func reload(force: Bool) {
		guard !closed else { return }
		loadTask?.cancel()
		loadTask = Task { [weak self, model] in
			guard !Task.isCancelled else { return }
			await model.loadInitial(force: force)
			guard !Task.isCancelled else { return }
			self?.refresh.endRefreshing()
			self?.loadTask = nil
		}
	}

	private func loadMore(near item: MyBangumiViewModel.Item? = nil) {
		guard !closed, loadTask == nil, model.hasMore else { return }
		loadTask = Task { [weak self, model] in
			guard !Task.isCancelled else { return }
			if let item { await model.loadMoreIfNeeded(currentItem: item) }
			else { await model.loadMore() }
			if !Task.isCancelled { self?.loadTask = nil }
		}
	}

	private func retry() {
		if model.failedPage == 1 { reload(force: true) }
		else { loadMore() }
	}

	private func render() {
		guard !closed, model.isCurrent() else { return }
		pendingRender = deferRender
		guard !deferRender else { return }
		let old = rows
		let next = model.items
		let state = next.isEmpty ? MineFeedFooterState.none : footerState
		if displayedFooter != state {
			displayedFooter = state
			if grid.isDragging || grid.isDecelerating {
				pendingFooterInvalidation = true
			} else {
				pendingFooterInvalidation = false
				UIView.performWithoutAnimation { grid.collectionViewLayout.invalidateLayout() }
			}
			for footer in grid.visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionFooter) {
				(footer as? MineFeedFooterView)?.configure(state: state) { [weak self] in self?.retry() }
			}
		}
		if old != next {
			UIView.performWithoutAnimation {
				if !old.isEmpty && next.count > old.count && next.starts(with: old) {
					grid.performBatchUpdates {
						self.rows = next
						self.grid.insertItems(at: (old.count..<next.count).map { IndexPath(item: $0, section: 0) })
					}
				} else if old.count == next.count && zip(old, next).allSatisfy({ $0.seasonId == $1.seasonId }) {
					rows = next
					let edits = rows.indices.filter { old[$0] != rows[$0] }
					grid.reconfigureItems(at: edits.map { IndexPath(item: $0, section: 0) })
				} else {
					rows = next
					grid.reloadData()
				}
			}
		}
		feedback.isHidden = !rows.isEmpty
		if rows.isEmpty {
			feedback.configuration = feedbackConfiguration()
			feedback.tintColor = .biliAccent
		}
	}

	var footerState: MineFeedFooterState {
		if model.isLoadingMore { return .loading }
		if let error = model.error { return .error(message: error, retryTitle: String(localized: "Retry")) }
		if model.hasMore && !model.isLoading { return .more(title: String(localized: "Load More")) }
		return .none
	}

	func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
		prefetchCoordinator.beginDragging(scrollView)
	}

	func scrollViewWillEndDragging(
		_ scrollView: UIScrollView,
		withVelocity velocity: CGPoint,
		targetContentOffset: UnsafeMutablePointer<CGPoint>
	) {
		prefetchCoordinator.willEndDragging(scrollView, velocity: velocity, target: targetContentOffset.pointee)
	}

	func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
		if !decelerate {
			prefetchCoordinator.endScrolling()
			flushPendingFooterInvalidation()
		}
	}

	func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
		prefetchCoordinator.endScrolling()
		flushPendingFooterInvalidation()
	}

	private func flushPendingFooterInvalidation() {
		guard pendingFooterInvalidation, !grid.isDragging, !grid.isDecelerating else { return }
		pendingFooterInvalidation = false
		UIView.performWithoutAnimation { grid.collectionViewLayout.invalidateLayout() }
	}

	func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
		let scale = UIKitCoverPipeline.resolvedDisplayScale(for: view)
		let contentWidth = max(1, grid.bounds.width - AppSpacing.inset * 2)
		let cols = FeedColumnPolicy.posterColumns(
			width: contentWidth,
			divided: view.activeVerticalDivision != nil,
			accessibility: traitCollection.preferredContentSizeCategory.isAccessibilityCategory
		)
		let colWidth = max(1, (contentWidth - AppSpacing.column * CGFloat(max(0, cols - 1))) / CGFloat(max(1, cols)))
		let box = CGSize(width: colWidth, height: max(1, (colWidth * 4 / 3).rounded()))
		prefetchCoordinator.prefetch(at: indexPaths, in: collectionView) { [weak self] indexPath in
			guard let self, rows.indices.contains(indexPath.item),
				  let cover = rows[indexPath.item].cover?.httpsURL, !cover.isEmpty else { return nil }
			return UIKitCoverPipeline.request(
				urlString: cover,
				drawnBox: box,
				displayMode: .fill,
				requestsServerCrop: true,
				scale: scale
			)
		}
	}

	func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
		prefetchCoordinator.cancelPrefetching(at: indexPaths)
	}

	func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String,
						at indexPath: IndexPath) -> UICollectionReusableView {
		let footer = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "footer", for: indexPath)
		(footer as? MineFeedFooterView)?.configure(state: displayedFooter) { [weak self] in self?.retry() }
		return footer
	}

	func feedbackConfiguration() -> UIContentUnavailableConfiguration {
		if model.awaitingInitialLoad || model.isLoading || model.isLoadingMore { return .loading() }
		var config = UIContentUnavailableConfiguration.empty()
		if let error = model.error {
			config.image = UIImage(systemName: "exclamationmark.triangle")
			config.text = String(localized: "Failed to Load")
			config.secondaryText = error
			config.button = .filled()
			config.button.title = String(localized: "Retry")
			config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.retry() }
		} else {
			config.image = UIImage(systemName: "play.square.stack")
			config.text = String(localized: "No Followed Titles")
			config.secondaryText = String(localized: "Titles you chase will appear here.")
		}
		return config
	}

	func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { rows.count }

	func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
		guard rows.indices.contains(indexPath.item), indexPath.item >= rows.count - 5, model.error == nil else { return }
		loadMore(near: rows[indexPath.item])
	}

	func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
		let cell = collectionView.dequeueReusableCell(withReuseIdentifier: MyBangumiCell.reuseID, for: indexPath)
		let item = rows[indexPath.item]
		let menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
			guard let self, canUse(item) else { completion([]); return }
			completion(menuActions(for: item))
		}])
		(cell as? MyBangumiCell)?.configure(item, menu: menu) { [weak self] in
			self?.openSeason(item)
		}
		return cell
	}

	private func canUse(_ item: MyBangumiViewModel.Item) -> Bool {
		!closed && model.isCurrent() && model.items.contains(item)
	}

	func openSeason(_ item: MyBangumiViewModel.Item) {
		guard canUse(item) else { return }
		if let episode = item.lastEpId, episode > 0 {
			jump.request(seasonId: item.seasonId, episodeId: episode)
		} else {
			jump.clear()
		}
		let zoom = RouteZoomSource(id: zoomRegistry.register(key: item.seasonId))
		navigate(.bangumiDetail(item.seasonId, zoom: zoom))
	}

	func menuActions(for item: MyBangumiViewModel.Item) -> [UIMenuElement] {
		let actions = BangumiFollowStatus.allCases.map { status in
			UIAction(title: status.label, image: UIImage(systemName: status.systemImage),
					 state: status.rawValue == item.followStatus ? .on : .off) { [weak self] _ in
				Task { [weak self] in
					guard let self, canUse(item) else { return }
					await model.updateStatus(for: item, to: status)
				}
			}
		}
		let unfollow = UIAction(title: String(localized: "Unfollow"), image: UIImage(systemName: "heart.slash"),
								attributes: .destructive) { [weak self] _ in
			Task { [weak self] in
				guard let self, canUse(item) else { return }
				await model.unfollow(item)
			}
		}
		return [UIMenu(options: .displayInline, children: actions), unfollow]
	}
}

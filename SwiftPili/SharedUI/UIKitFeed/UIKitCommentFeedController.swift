import UIKit

enum CommentFeedSectionKey: Hashable, Sendable {
	case header, block(AnyHashableSendable), items, skeletons, footer
}

enum CommentFeedCellKey: Hashable, Sendable {
	case header(AnyHashableSendable)
	case item(AnyHashableSendable)
	case skeleton(Int)
	case footer
}

struct CommentFeedSnapshotDiffInput {
	let oldConfig: UIKitCommentFeedConfiguration
	let newConfig: UIKitCommentFeedConfiguration
	let oldEnv: CommentFeedEnvironmentSnapshot
	let newEnv: CommentFeedEnvironmentSnapshot
	let oldOrderedIDs: [AnyHashableSendable]
	let oldItemByID: [AnyHashableSendable: UIKitCommentFeedItem]
	let oldHeaderByID: [AnyHashableSendable: UIKitCommentFeedItem]
	var retainsRows = false
}

@MainActor
final class UIKitCommentFeedViewController: UIViewController,
	UICollectionViewDelegate,
	UICollectionViewDataSourcePrefetching {
	lazy var collectionView: UICollectionView = {
		let view = UICollectionView(frame: .zero, collectionViewLayout: makeCollectionLayout())
		view.backgroundColor = .clear
		view.alwaysBounceVertical = true
		view.delegate = self
		view.prefetchDataSource = self
		if PerformanceFixture.isEnabled { view.accessibilityIdentifier = "fixture.comments" }
		return view
	}()

	let refreshControl = UIRefreshControl()
	let prefetchCoordinator = UIKitPrefetchCoordinator()
	var panelActive = true {
		didSet {
			guard panelActive != oldValue else { return }
			prefetchCoordinator.isActive = panelActive && viewIfLoaded?.window != nil
			rowInteractionState.panelActive = panelActive
			if isViewLoaded {
				for case let cell as UIKitCommentFeedCell in collectionView.visibleCells {
					cell.row?.updateVisibility()
				}
			}
			if !panelActive {
				scrollRevision &+= 1
				scrollSettleTask?.cancel()
				if geometryTask != nil || settleGeometryTask != nil { pendingGeometry = true }
				geometryTask?.cancel()
				geometryTask = nil
				settleGeometryTask?.cancel()
				settleGeometryTask = nil
				paginationTask?.cancel()
				paginationTask = nil
				pendingPaginationID = nil
				setAIFilterDeferred(false)
			} else if pendingGeometry {
				pendingGeometry = false
				scheduleGeometryReconfigure()
			}
		}
	}
	let rowInteractionState = CommentRowInteractionState()
	var dataSource: UICollectionViewDiffableDataSource<CommentFeedSectionKey, CommentFeedCellKey>?
	var currentSections: [CommentFeedSectionKey] = []

	var config = UIKitCommentFeedConfiguration()
	var hostEnvironment = CommentFeedEnvironment()
	var orderedHeaderIDs: [AnyHashableSendable] = []
	var usesBlockSections = false
	var blockHeights: [AnyHashableSendable: (width: CGFloat, size: UIContentSizeCategory, height: CGFloat)] = [:]
	var headerByID: [AnyHashableSendable: UIKitCommentFeedItem] = [:]
	var orderedItemIDs: [AnyHashableSendable] = []
	var itemByID: [AnyHashableSendable: UIKitCommentFeedItem] = [:]
	private var itemIndexByID: [AnyHashableSendable: Int] = [:]

	private var fillsPanel = false

	func setPanelWidthOverride(_ enabled: Bool) {
		guard enabled != fillsPanel,
			  let layout = collectionView.collectionViewLayout as? UICollectionViewCompositionalLayout else { return }
		fillsPanel = enabled
		let configuration = layout.configuration
		configuration.contentInsetsReference = enabled ? .none : .safeArea
		layout.configuration = configuration
		view.setNeedsLayout()
	}

	var currentColumnWidth: CGFloat = FeedWidth.seed
	private var hasAppliedInitialSnapshot = false
	private var externalBottomSafeAreaInset: CGFloat = 0
	private var activeRefreshToken: UUID?
	private var scrollRevision: UInt64 = 0
	private var refreshTask: Task<Void, Never>?
	private var lastReportedScrollOffset: CGFloat?
	var pendingScrollToItemID: AnyHashableSendable?
	struct ReadingAnchor {
		let id: AnyHashableSendable
		let fraction: CGFloat
		var fallbackIDs: [AnyHashableSendable] = []
	}
	var readingAnchor: ReadingAnchor?
	private var deferredAIFilter = false

	func captureReadingAnchor() -> ReadingAnchor? {
		guard isViewLoaded, !collectionView.isTracking, !collectionView.isDecelerating else { return nil }
		let top = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
		guard top > 1 else { return nil }
		for path in collectionView.indexPathsForVisibleItems.sorted() {
			guard let key = dataSource?.itemIdentifier(for: path),
				  case .item(let id) = key,
				  let frame = collectionView.layoutAttributesForItem(at: path)?.frame,
				  frame.height > 0, frame.maxY > top else { continue }
			let fraction = max(0, min(1, (top - frame.minY) / frame.height))
			var fallbacks: [AnyHashableSendable] = []
			if let index = itemIndexByID[id] {
				for delta in 1 ... 4 {
					if index + delta < orderedItemIDs.count { fallbacks.append(orderedItemIDs[index + delta]) }
					if index - delta >= 0 { fallbacks.append(orderedItemIDs[index - delta]) }
				}
			}
			return ReadingAnchor(id: id, fraction: fraction, fallbackIDs: fallbacks)
		}
		return nil
	}

	private func setAIFilterDeferred(_ deferred: Bool) {
		guard deferred != deferredAIFilter else { return }
		deferredAIFilter = deferred
		if deferred {
			CommentAIFilterEngine.shared.beginInteractionDeferral()
		} else {
			CommentAIFilterEngine.shared.endInteractionDeferral()
		}
	}
	private var lastHandledScrollToItemID: AnyHashableSendable?
	private var geometryTask: Task<Void, Never>?
	private var pendingGeometry = false
	private var settleGeometryTask: Task<Void, Never>?
	private var scrollTask: Task<Void, Never>?
	private var scrollSettleTask: Task<Void, Never>?
	private var paginationTask: Task<Void, Never>?
	private var pendingPaginationID: AnyHashableSendable?

	override func viewDidLoad() {
		super.viewDidLoad()
		edgesForExtendedLayout = .all
		extendedLayoutIncludesOpaqueBars = true
		view.backgroundColor = .clear

		collectionView.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(collectionView)
		NSLayoutConstraint.activate([
			collectionView.topAnchor.constraint(equalTo: view.topAnchor),
			collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
		])

		refreshControl.addTarget(self, action: #selector(handleRefreshControl), for: .valueChanged)
		syncRefreshControlAttachment()
		dataSource = makeDiffableDataSource(for: collectionView)
		registerTraitObservers()
		if seedColumnWidthFromCollectionViewIfReady() {
			hasAppliedInitialSnapshot = true
			applySnapshot()
		}
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		prefetchCoordinator.isActive = panelActive
		// Wait for a valid laid-out width before locking the initial snapshot; applying at
		// zero width leaves cells stuck at estimated heights when real width matches FeedWidth.seed.
		if !hasAppliedInitialSnapshot, seedColumnWidthFromCollectionViewIfReady() {
			hasAppliedInitialSnapshot = true
			applySnapshot()
		}
		performPendingScrollIfReady()
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		prefetchCoordinator.isActive = false
		scrollRevision &+= 1
		scrollSettleTask?.cancel()
		setAIFilterDeferred(false)
	}

	override func viewSafeAreaInsetsDidChange() {
		super.viewSafeAreaInsetsDidChange()
		syncBottomSafeAreaIfNeeded()
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		syncBottomSafeAreaIfNeeded()
		let width = measuredColumnWidth(for: collectionView.bounds.width, safeAreaInsets: fillsPanel ? .zero : collectionView.safeAreaInsets)
		if !hasAppliedInitialSnapshot {
			if width > 1 {
				currentColumnWidth = width
				hasAppliedInitialSnapshot = true
				applySnapshot()
			}
		} else if width > 1, abs(width - currentColumnWidth) > 0.5 {
			currentColumnWidth = width
			prefetchCoordinator.cancelAll()
			performWithoutLayoutAnimations {
				collectionView.collectionViewLayout.invalidateLayout()
			}
			scheduleGeometryReconfigure()
		}
		performPendingScrollIfReady()
	}

	func updateBottomInset(_ inset: CGFloat) {
		externalBottomSafeAreaInset = max(0, inset)
		if isViewLoaded { syncBottomSafeAreaIfNeeded() }
	}

	func tearDown() {
		activeRefreshToken = nil
		refreshTask?.cancel()
		refreshTask = nil
		geometryTask?.cancel()
		settleGeometryTask?.cancel()
		settleGeometryTask = nil
		geometryTask = nil
		scrollTask?.cancel()
		scrollTask = nil
		scrollSettleTask?.cancel()
		scrollSettleTask = nil
		paginationTask?.cancel()
		paginationTask = nil
		pendingPaginationID = nil
		prefetchCoordinator.isActive = false
		setAIFilterDeferred(false)
		rowInteractionState.reset()
	}

	func apply(
		config newConfig: UIKitCommentFeedConfiguration,
		environment newEnv: CommentFeedEnvironment,
		externalBottomSafeAreaInset newBottomInset: CGFloat
	) {
		let oldCount = config.rows?.comments.count ?? 0
		let count = newConfig.rows?.comments.count ?? newConfig.items.count
		let retainsRows = newConfig.rows != nil && newConfig.rows?.series == config.rows?.series
			&& newConfig.rows?.extra == config.rows?.extra && count >= oldCount
			&& (newConfig.rows?.comments.prefix(oldCount).elementsEqual(config.rows?.comments ?? [], by: { $0.rpid == $1.rpid }) == true)
		let previousAnchor = readingAnchor == nil && newConfig.scrollToItemID == nil && count < orderedItemIDs.count
			? captureReadingAnchor() : nil
		let diffInput = CommentFeedSnapshotDiffInput(
			oldConfig: config,
			newConfig: newConfig,
			oldEnv: hostEnvironment.snapshot,
			newEnv: newEnv.snapshot,
			oldOrderedIDs: orderedItemIDs,
			oldItemByID: retainsRows ? [:] : itemByID,
			oldHeaderByID: headerByID,
			retainsRows: retainsRows
		)

		if newConfig.onScrollOffsetChange == nil {
			lastReportedScrollOffset = nil
		}
		config = newConfig
		hostEnvironment = newEnv
		applyEnvironmentTraits(newEnv.snapshot)
		collectionView.showsVerticalScrollIndicator = newConfig.showsScrollIndicators
		collectionView.keyboardDismissMode = newConfig.keyboardDismissMode

		updateBottomInset(newBottomInset)
		if isViewLoaded { syncRefreshControlAttachment() }

		rebuildCaches(from: newConfig, retainedCount: retainsRows ? oldCount : nil)
		updateScrollTarget(newConfig.scrollToItemID)

		guard isViewLoaded else { return }
		if !hasAppliedInitialSnapshot {
			guard seedColumnWidthFromCollectionViewIfReady() else {
				schedulePendingScrollIfNeeded()
				return
			}
			hasAppliedInitialSnapshot = true
			applySnapshot()
			schedulePendingScrollIfNeeded()
			return
		}
		if layoutMetricsChanged(old: diffInput.oldConfig, new: newConfig) {
			performWithoutLayoutAnimations {
				collectionView.collectionViewLayout.invalidateLayout()
			}
		}
		let reconfigures = computeReconfigureKeys(diffInput)
		let reloads = Set(reconfigures.filter { key in
			switch key {
			case .header(let id): return (diffInput.oldHeaderByID[id]?.comment != nil) != (headerByID[id]?.comment != nil)
			case .item(let id): return !retainsRows && (diffInput.oldItemByID[id]?.comment != nil) != (itemByID[id]?.comment != nil)
			case .footer, .skeleton: return false
			}
		})
		let resetsScroll = !retainsRows && shouldResetScrollToTop(
			oldIDs: diffInput.oldOrderedIDs,
			newIDs: orderedItemIDs,
			skeletonCount: newConfig.skeletonCount
		)
		if !resetsScroll, let previousAnchor, itemByID[previousAnchor.id] == nil,
		   previousAnchor.fallbackIDs.contains(where: { itemByID[$0] != nil }) {
			readingAnchor = previousAnchor
		}
		applySnapshot(reconfigureKeys: reconfigures, reloadKeys: reloads, resetScrollToTop: resetsScroll,
					  retainedCount: retainsRows ? diffInput.oldOrderedIDs.count : nil)
		schedulePendingScrollIfNeeded()
	}

	// MARK: - UICollectionViewDelegate & Prefetch

	func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
		false
	}

	func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
		false
	}

	func collectionView(
		_ collectionView: UICollectionView,
		willDisplay cell: UICollectionViewCell,
		forItemAt indexPath: IndexPath
	) {
		guard panelActive, config.onWillDisplayItemAt != nil,
			  let key = dataSource?.itemIdentifier(for: indexPath),
			  case .item(let id) = key,
			  paginationIndex(for: id) != nil else { return }
		pendingPaginationID = id
		guard paginationTask == nil else { return }
		// Starting pagination publishes observable state. Let UIKit finish the display pass first.
		paginationTask = Task { @MainActor [weak self] in
			guard let self, !Task.isCancelled else { return }
			paginationTask = nil
			let id = pendingPaginationID
			pendingPaginationID = nil
			guard let id, let index = paginationIndex(for: id) else { return }
			config.onWillDisplayItemAt?(index)
		}
	}

	private func paginationIndex(for id: AnyHashableSendable) -> Int? {
		guard let index = itemIndexByID[id] else { return nil }
		let threshold = max(0, orderedItemIDs.count - max(1, config.thresholdOffset))
		return index >= threshold ? index : nil
	}

	func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
								   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
		prefetchCoordinator.willEndDragging(scrollView, velocity: velocity, target: targetContentOffset.pointee)
		setAIFilterDeferred(true)
	}

	func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
		if !decelerate {
			prefetchCoordinator.endScrolling()
			setAIFilterDeferred(false)
			CommentRowRelayout.flushIfNeeded(collectionView)
		}
	}

	func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
		prefetchCoordinator.endScrolling()
		setAIFilterDeferred(false)
		CommentRowRelayout.flushIfNeeded(collectionView)
	}

	func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
		prefetchCoordinator.beginDragging(scrollView)
		setAIFilterDeferred(true)
		scrollRevision &+= 1
		readingAnchor = nil
		if let pendingScrollToItemID {
			lastHandledScrollToItemID = pendingScrollToItemID
			self.pendingScrollToItemID = nil
		}
		scrollTask?.cancel()
		scrollSettleTask?.cancel()
		scrollSettleTask = nil
	}

	func scrollViewDidScroll(_ scrollView: UIScrollView) {
		guard let onScrollOffsetChange = config.onScrollOffsetChange else { return }
		let offset = -(scrollView.contentOffset.y + scrollView.adjustedContentInset.top)
		if let last = lastReportedScrollOffset, abs(last - offset) <= 0.25 { return }
		lastReportedScrollOffset = offset
		onScrollOffsetChange(offset)
	}

	func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
		prefetchCoordinator.endScrolling()
		setAIFilterDeferred(false)
		CommentRowRelayout.flushIfNeeded(collectionView)
	}

	func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
		prefetchCoordinator.endScrolling()
		setAIFilterDeferred(false)
		CommentRowRelayout.flushIfNeeded(collectionView)
	}

	func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
		prefetchCoordinator.prefetch(at: indexPaths, in: collectionView) { [weak self] indexPath in
			self?.prefetchRequests(for: indexPath) ?? []
		}
	}

	func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
		prefetchCoordinator.cancelPrefetching(at: indexPaths)
	}
}

private extension UIKitCommentFeedViewController {
	func rebuildCaches(from newConfig: UIKitCommentFeedConfiguration, retainedCount: Int?) {
		let trace = FeedPerformanceSignposts.start("CommentIndexes")
		defer { FeedPerformanceSignposts.finish("CommentIndexes", trace) }
		var headers: [AnyHashableSendable] = []
		headers.reserveCapacity(newConfig.headerItems.count)
		var headerMap: [AnyHashableSendable: UIKitCommentFeedItem] = [:]
		headerMap.reserveCapacity(newConfig.headerItems.count)
		for item in newConfig.headerItems where headerMap[item.id] == nil {
			headers.append(item.id)
			headerMap[item.id] = item
		}
		usesBlockSections = headerMap.values.contains { $0.estimatedHeight != nil }
		if !blockHeights.isEmpty {
			blockHeights = blockHeights.filter { id, _ in
				guard let next = headerMap[id], next.estimatedHeight != nil else { return false }
				return !next.needsUpdate(from: headerByID[id])
			}
		}
		orderedHeaderIDs = headers
		headerByID = headerMap

		if let rows = newConfig.rows {
			if retainedCount == nil {
				orderedItemIDs = []
				itemByID = [:]
				itemIndexByID = [:]
			}
			let newComments = Array(rows.comments.dropFirst(retainedCount ?? 0))
			for comment in newComments {
				let id = AnyHashableSendable(comment.rpid)
				guard itemIndexByID[id] == nil else { continue }
				itemIndexByID[id] = orderedItemIDs.count
				orderedItemIDs.append(id)
				itemByID[id] = UIKitCommentFeedItem(
					comment: comment,
					extraFingerprint: rows.extra,
					prefetchAvatarPointSize: rows.prefetchAvatarPointSize
				)
			}
			if !newComments.isEmpty, CommentAIFilterEngine.shared.isEnabled {
				let upMid = newComments.first.flatMap { rows.makeRow($0).upMid }
				CommentAIFilterEngine.shared.prewarmHeuristics(for: newComments, upMid: upMid)
			}
			return
		}

		var ids: [AnyHashableSendable]
		var itemsMap: [AnyHashableSendable: UIKitCommentFeedItem]
		var indexMap: [AnyHashableSendable: Int]
		let prefixCount = orderedItemIDs.count
		let canExtendPrefix = prefixCount > 0
			&& newConfig.items.count > prefixCount
			&& newConfig.items[0].id == orderedItemIDs[0]
			&& newConfig.items[prefixCount - 1].id == orderedItemIDs[prefixCount - 1]
			&& zip(orderedItemIDs, newConfig.items.prefix(prefixCount)).allSatisfy { $0 == $1.id }
		if canExtendPrefix {
			ids = orderedItemIDs
			itemsMap = itemByID
			indexMap = itemIndexByID
			ids.reserveCapacity(newConfig.items.count)
			for i in 0 ..< prefixCount {
				itemsMap[orderedItemIDs[i]] = newConfig.items[i]
			}
			for item in newConfig.items.dropFirst(prefixCount) where itemsMap[item.id] == nil {
				indexMap[item.id] = ids.count
				ids.append(item.id)
				itemsMap[item.id] = item
			}
		} else {
			ids = []
			ids.reserveCapacity(newConfig.items.count)
			itemsMap = [:]
			itemsMap.reserveCapacity(newConfig.items.count)
			indexMap = [:]
			indexMap.reserveCapacity(newConfig.items.count)
			for item in newConfig.items where itemsMap[item.id] == nil {
				indexMap[item.id] = ids.count
				ids.append(item.id)
				itemsMap[item.id] = item
			}
		}
		orderedItemIDs = ids
		itemByID = itemsMap
		itemIndexByID = indexMap
	}

	func applyEnvironmentTraits(_ snapshot: CommentFeedEnvironmentSnapshot) {
		if overrideUserInterfaceStyle != snapshot.colorScheme {
			overrideUserInterfaceStyle = snapshot.colorScheme
		}
		if !traitOverrides.contains(UITraitPreferredContentSizeCategory.self)
			|| traitOverrides.preferredContentSizeCategory != snapshot.dynamicTypeSize {
			traitOverrides.preferredContentSizeCategory = snapshot.dynamicTypeSize
		}
	}

	func seedColumnWidthFromCollectionViewIfReady() -> Bool {
		guard collectionView.bounds.width > 1 else { return false }
		let width = measuredColumnWidth(
			for: collectionView.bounds.width,
			safeAreaInsets: fillsPanel ? .zero : collectionView.safeAreaInsets
		)
		guard width > 1 else { return false }
		currentColumnWidth = width
		return true
	}

	func syncBottomSafeAreaIfNeeded() {
		let targetInset = config.ignoresBottomSafeArea ? externalBottomSafeAreaInset : 0
		let desiredAdditional = CollectionBottomInset.additional(
			required: targetInset, safeArea: view.safeAreaInsets.bottom, applied: additionalSafeAreaInsets.bottom
		)
		guard abs(additionalSafeAreaInsets.bottom - desiredAdditional) > 0.5 else { return }
		if hasAppliedInitialSnapshot, view.window != nil {
			additionalSafeAreaInsets.bottom = desiredAdditional
		} else {
			performWithoutLayoutAnimations {
				additionalSafeAreaInsets.bottom = desiredAdditional
			}
		}
	}

	func syncRefreshControlAttachment() {
		let wantsRefresh = config.onRefresh != nil
		if wantsRefresh, collectionView.refreshControl !== refreshControl {
			collectionView.refreshControl = refreshControl
		} else if !wantsRefresh, collectionView.refreshControl != nil {
			activeRefreshToken = nil
			refreshTask?.cancel()
			refreshTask = nil
			refreshControl.endRefreshing()
			collectionView.refreshControl = nil
		}
	}

	@objc func handleRefreshControl() {
		guard let onRefresh = config.onRefresh else {
			refreshControl.endRefreshing()
			return
		}
		refreshTask?.cancel()
		let token = UUID()
		let revision = scrollRevision
		activeRefreshToken = token
		refreshTask = Task { @MainActor [weak self] in
			guard let self else { return }
			let didPublishNewTop = await onRefresh()
			guard !Task.isCancelled, activeRefreshToken == token else { return }
			activeRefreshToken = nil
			refreshControl.endRefreshing()
			if didPublishNewTop, revision == scrollRevision, panelActive, collectionView.window != nil,
			   !collectionView.isTracking, !collectionView.isDecelerating {
				let top = CGPoint(x: 0, y: -collectionView.adjustedContentInset.top)
				collectionView.setContentOffset(top, animated: !UIAccessibility.isReduceMotionEnabled)
			}
		}
	}

	func updateScrollTarget(_ newTarget: AnyHashableSendable?) {
		if newTarget != nil { readingAnchor = nil }
		let active = pendingScrollToItemID ?? lastHandledScrollToItemID
		guard newTarget != active else { return }
		scrollSettleTask?.cancel()
		if let newTarget {
			scrollRevision &+= 1
			pendingScrollToItemID = newTarget
		} else {
			pendingScrollToItemID = nil
			lastHandledScrollToItemID = nil
		}
	}

	func schedulePendingScrollIfNeeded() {
		guard pendingScrollToItemID != nil || readingAnchor != nil else { return }
		scrollTask?.cancel()
		scrollTask = Task { @MainActor [weak self] in
			guard let self, !Task.isCancelled else { return }
			performPendingScrollIfReady()
		}
	}

	func performPendingScrollIfReady() {
		guard panelActive else { return }
		if let anchor = readingAnchor, pendingScrollToItemID == nil,
		   let source = dataSource,
		   collectionView.window != nil, collectionView.bounds.height > 0,
		   collectionView.bounds.width > 0, hasAppliedInitialSnapshot {
			let resolved: (IndexPath, CGFloat)?
			if let exact = source.indexPath(for: .item(anchor.id)) {
				resolved = (exact, anchor.fraction)
			} else if let fallback = anchor.fallbackIDs.lazy.compactMap({ source.indexPath(for: .item($0)) }).first {
				resolved = (fallback, 0)
			} else {
				resolved = nil
			}
			if let (path, fraction) = resolved {
				readingAnchor = nil
				scrollSettleTask?.cancel()
				collectionView.layoutIfNeeded()
				collectionView.scrollToItem(at: path, at: .top, animated: false)
				collectionView.layoutIfNeeded()
				guard let frame = collectionView.layoutAttributesForItem(at: path)?.frame else { return }
				let inset = collectionView.adjustedContentInset
				let y = frame.minY + frame.height * fraction - inset.top
				let limit = collectionView.contentSize.height + inset.bottom - collectionView.bounds.height
				collectionView.contentOffset.y = max(-inset.top, min(limit, y))
				return
			}
		}
		guard let targetID = pendingScrollToItemID,
			  let dataSource,
			  collectionView.window != nil,
			  collectionView.bounds.height > 0 else { return }
		let indexPath = dataSource.indexPath(for: .item(targetID))
			?? dataSource.indexPath(for: .header(targetID))
		guard let indexPath else { return }
		pendingScrollToItemID = nil
		lastHandledScrollToItemID = targetID
		let animated = !UIAccessibility.isReduceMotionEnabled
		collectionView.layoutIfNeeded()
		collectionView.scrollToItem(
			at: indexPath,
			at: config.scrollToPosition,
			animated: animated
		)
		// Self-sizing compositional cells above the target may adjust height during scroll;
		// run a single settle check to guarantee the jumped comment lands cleanly in view.
		scrollSettleTask?.cancel()
		scrollSettleTask = Task { @MainActor [weak self] in
			try? await Task.sleep(for: .milliseconds(220))
			guard let self, !Task.isCancelled, self.panelActive,
				  self.collectionView.window != nil,
				  let resolvedIndexPath = self.dataSource?.indexPath(for: .item(targetID))
					?? self.dataSource?.indexPath(for: .header(targetID))
			else { return }
			self.collectionView.layoutIfNeeded()
			let visibleBounds = self.collectionView.bounds.inset(by: self.collectionView.adjustedContentInset)
			guard visibleBounds.height > 0 else { return }
			if let attrs = self.collectionView.layoutAttributesForItem(at: resolvedIndexPath) {
				let isComfortablyVisible = attrs.frame.minY >= visibleBounds.minY + 4
					&& attrs.frame.maxY <= visibleBounds.maxY - 4
				if !isComfortablyVisible {
					self.collectionView.scrollToItem(
						at: resolvedIndexPath,
						at: self.config.scrollToPosition,
						animated: animated
					)
				}
			}
		}
	}

	func scheduleGeometryReconfigure() {
		guard panelActive else { pendingGeometry = true; return }
		if geometryTask == nil {
			geometryTask = Task { @MainActor [weak self] in
				guard let self, !Task.isCancelled else { return }
				geometryTask = nil
				guard collectionView.window != nil else { return }
				reconfigureCommentCells(at: collectionView.indexPathsForVisibleItems)
			}
		}
		settleGeometryTask?.cancel()
		settleGeometryTask = Task { @MainActor [weak self] in
			do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
			guard let self, !Task.isCancelled else { return }
			settleGeometryTask = nil
			guard collectionView.window != nil else { return }
			applySnapshot(reconfigureAll: true)
		}
	}

	func registerTraitObservers() {
		registerForTraitChanges([
			UITraitHorizontalSizeClass.self,
			UITraitPreferredContentSizeCategory.self,
			UITraitDisplayScale.self,
		]) { (self: UIKitCommentFeedViewController, _) in
			self.prefetchCoordinator.cancelAll()
			self.performWithoutLayoutAnimations {
				self.collectionView.collectionViewLayout.invalidateLayout()
			}
			self.scheduleGeometryReconfigure()
		}
	}

	func prefetchRequests(for indexPath: IndexPath) -> [UIKitCoverPipeline.CoverRequest] {
		guard let key = dataSource?.itemIdentifier(for: indexPath) else { return [] }
		let scale = UIKitCoverPipeline.resolvedDisplayScale(for: view)
		switch key {
		case .header(let id):
			guard let item = headerByID[id], let provider = item.prefetchRequests else { return [] }
			let width = currentColumnWidth > 1 ? currentColumnWidth : FeedWidth.seed
			return provider(width, scale)
		case .item(let id):
			guard let item = itemByID[id], let comment = item.comment else { return [] }
			return UIKitCommentPrefetchExtractor.coverRequests(
				for: comment,
				avatarPointSize: item.prefetchAvatarPointSize,
				contentWidth: currentColumnWidth > 1
					? max(1, currentColumnWidth - item.prefetchAvatarPointSize - (item.prefetchAvatarPointSize == 30 ? 10 : 12))
					: CommentMediaMetrics.maxWidth,
				scale: scale
			)
		default:
			return []
		}
	}
}

extension UIKitCommentFeedViewController {
	func warmInitialPrefetchIfNeeded() {
		guard let itemsSection = currentSections.firstIndex(of: .items),
			  !orderedItemIDs.isEmpty else { return }
		let limit = min(12, orderedItemIDs.count)
		let indexPaths = (0 ..< limit).map { IndexPath(item: $0, section: itemsSection) }
		prefetchCoordinator.prefetch(at: indexPaths, in: collectionView) { [weak self] indexPath in
			self?.prefetchRequests(for: indexPath) ?? []
		}
	}
}

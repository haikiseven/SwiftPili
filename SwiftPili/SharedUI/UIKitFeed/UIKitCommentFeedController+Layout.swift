import OSLog
import UIKit

extension UIKitCommentFeedViewController {
	func makeCollectionLayout() -> UICollectionViewLayout {
		UICollectionViewCompositionalLayout { [weak self] sectionIndex, environment in
			guard let self else { return Self.makeEmptyFallbackSection() }
			// Diffable owns the section order during an update; the cached list only covers the moment before its first snapshot.
			// Long articles avoid copying every section identifier per paragraph.
			let sections = usesBlockSections ? currentSections : (dataSource?.snapshot().sectionIdentifiers ?? [])
			let order = sections.isEmpty ? currentSections : sections
			guard sectionIndex < order.count else { return Self.makeEmptyFallbackSection() }
			return makeSectionLayout(
				order[sectionIndex],
				effectiveWidth: environment.container.effectiveContentSize.width,
				isFirst: sectionIndex == 0,
				isLast: sectionIndex == order.count - 1
			)
		}
	}

	private static func makeEmptyFallbackSection() -> NSCollectionLayoutSection {
		let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(1))
		let group = NSCollectionLayoutGroup.horizontal(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)])
		return NSCollectionLayoutSection(group: group)
	}

	func measuredColumnWidth(for boundsWidth: CGFloat, safeAreaInsets: UIEdgeInsets) -> CGFloat {
		let insetWidth = boundsWidth - safeAreaInsets.left - safeAreaInsets.right
		return max(0, insetWidth - resolvedSideInset(for: insetWidth) * 2)
	}

	func makeDiffableDataSource(
		for collectionView: UICollectionView
	) -> UICollectionViewDiffableDataSource<CommentFeedSectionKey, CommentFeedCellKey> {
		typealias Registration = UICollectionView.CellRegistration<UIKitCommentFeedCell, CommentFeedCellKey>
		let configure: Registration.Handler = { [weak self] cell, _, key in
			self?.configureNativeCell(cell, for: key)
		}
		let rowReg = Registration(handler: configure)
		let chromeReg = Registration(handler: configure)
		let skeletonReg = UICollectionView.CellRegistration<UIKitCommentSkeletonCell, Int>(
			handler: { cell, _, index in
				cell.configure(accessibilityLabel: index == 0 ? String(localized: "Loading comments") : nil)
			}
		)
		return UICollectionViewDiffableDataSource<CommentFeedSectionKey, CommentFeedCellKey>(
			collectionView: collectionView
		) { [weak self] collection, indexPath, cellKey in
			let isRow: Bool
			switch cellKey {
			case .skeleton(let index):
				return collection.dequeueConfiguredReusableCell(using: skeletonReg, for: indexPath, item: index)
			case .header(let id): isRow = self?.headerByID[id]?.comment != nil
			case .item(let id): isRow = self?.itemByID[id]?.comment != nil
			case .footer: isRow = false
			}
			return collection.dequeueConfiguredReusableCell(using: isRow ? rowReg : chromeReg, for: indexPath, item: cellKey)
		}
	}

	func performWithoutLayoutAnimations(_ body: () -> Void) {
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		UIView.performWithoutAnimation {
			body()
		}
		CATransaction.commit()
	}

	func shouldResetScrollToTop(
		oldIDs: [AnyHashableSendable],
		newIDs: [AnyHashableSendable],
		skeletonCount: Int
	) -> Bool {
		guard !oldIDs.isEmpty else { return false }
		if newIDs.isEmpty { return skeletonCount > 0 }
		if oldIDs == newIDs { return false }
		if newIDs.count > oldIDs.count, newIDs.prefix(oldIDs.count).elementsEqual(oldIDs) {
			return false
		}
		let oldSet = Set(oldIDs)
		let newSet = Set(newIDs)
		if newSet.isSubset(of: oldSet) || oldSet.isSubset(of: newSet) {
			let shared = oldSet.intersection(newSet)
			return oldIDs.filter { shared.contains($0) } != newIDs.filter { shared.contains($0) }
		}
		return true
	}

	func applySnapshot(
		reconfigureKeys: [CommentFeedCellKey] = [],
		reloadKeys: Set<CommentFeedCellKey> = [],
		reconfigureAll: Bool = false,
		resetScrollToTop: Bool = false,
		retainedCount: Int? = nil
	) {
		guard let dataSource else { return }
		let oldSnapshot = dataSource.snapshot()
		let trace = FeedPerformanceSignposts.start("CommentSnapshot")
		defer { FeedPerformanceSignposts.finish("CommentSnapshot", trace) }
		guard let snapshot = buildSnapshot(
				  currentSnapshot: oldSnapshot,
				  reconfigureKeys: reconfigureKeys,
				  reloadKeys: reloadKeys,
				  retainedCount: retainedCount,
				  reconfigureAll: reconfigureAll
			  ) else { return }
		let oldSections = oldSnapshot.sectionIdentifiers
		let newSections = snapshot.sectionIdentifiers
		let replacedSkeletonOrItems = (oldSections.contains(.skeletons) != newSections.contains(.skeletons))
			|| (oldSections.contains(.items) != newSections.contains(.items))
		let isSkeletonToItems = oldSections.contains(.skeletons) && newSections.contains(.items)
		let shouldResetOffset = (resetScrollToTop || (isSkeletonToItems && !collectionView.isDecelerating))
			&& !refreshControl.isRefreshing
			&& !collectionView.isTracking
			&& !collectionView.isDragging
			&& pendingScrollToItemID == nil
		let usesFullReload = resetScrollToTop || replacedSkeletonOrItems
		if !oldSections.contains(.items) && newSections.contains(.items) {
			collectionView.addContentRevealFade()
		}
		performWithoutLayoutAnimations {
			if shouldResetOffset {
				resetContentOffsetToTopIfNeeded()
			}
			currentSections = newSections
			if usesFullReload {
				// Full dataset or section-topology swaps (skeletons <-> items, sort change)
				// reset CompositionalLayout's self-sizing solver so stale cell heights cannot overlap.
				dataSource.applySnapshotUsingReloadData(snapshot)
			} else {
				dataSource.apply(snapshot, animatingDifferences: false)
			}
			if shouldResetOffset {
				collectionView.layoutIfNeeded()
				resetContentOffsetToTopIfNeeded()
			}
		}
		if usesFullReload || !oldSections.contains(.items) {
			warmInitialPrefetchIfNeeded()
		}
	}

	private func snapshotStructureMatches(
		_ currentSnapshot: NSDiffableDataSourceSnapshot<CommentFeedSectionKey, CommentFeedCellKey>
	) -> Bool {
		var expectedSections: [CommentFeedSectionKey] = []
		expectedSections.reserveCapacity(4)
		if usesBlockSections {
			expectedSections.append(contentsOf: orderedHeaderIDs.map(CommentFeedSectionKey.block))
		} else if !orderedHeaderIDs.isEmpty {
			expectedSections.append(.header)
		}
		if !orderedItemIDs.isEmpty {
			expectedSections.append(.items)
		} else if config.skeletonCount > 0 {
			expectedSections.append(.skeletons)
		}
		if config.hasFooter { expectedSections.append(.footer) }
		guard currentSnapshot.sectionIdentifiers == expectedSections else { return false }

		if !usesBlockSections && !orderedHeaderIDs.isEmpty {
			let existingHeaders = currentSnapshot.itemIdentifiers(inSection: .header)
			guard existingHeaders.count == orderedHeaderIDs.count else { return false }
			for (existing, id) in zip(existingHeaders, orderedHeaderIDs) where existing != .header(id) {
				return false
			}
		}
		if !orderedItemIDs.isEmpty {
			let existingItems = currentSnapshot.itemIdentifiers(inSection: .items)
			guard existingItems.count == orderedItemIDs.count else { return false }
			for (existing, id) in zip(existingItems, orderedItemIDs) where existing != .item(id) {
				return false
			}
		} else if config.skeletonCount > 0 {
			guard currentSnapshot.numberOfItems(inSection: .skeletons) == config.skeletonCount else {
				return false
			}
		}
		return true
	}

	private func extending(
		_ currentSnapshot: NSDiffableDataSourceSnapshot<CommentFeedSectionKey, CommentFeedCellKey>,
		from count: Int, reconfigureKeys: [CommentFeedCellKey], reloadKeys: Set<CommentFeedCellKey>
	) -> NSDiffableDataSourceSnapshot<CommentFeedSectionKey, CommentFeedCellKey> {
		var next = currentSnapshot
		let appended = orderedItemIDs.dropFirst(count).map { CommentFeedCellKey.item($0) }
		if !appended.isEmpty { next.appendItems(appended, toSection: .items) }
		let hadFooter = next.sectionIdentifiers.contains(.footer)
		if config.hasFooter && !hadFooter {
			next.appendSections([.footer])
			next.appendItems([.footer], toSection: .footer)
		} else if !config.hasFooter && hadFooter {
			next.deleteSections([.footer])
		}
		var seen: Set<CommentFeedCellKey> = []
		let targets = reconfigureKeys.filter {
			currentSnapshot.indexOfItem($0) != nil && next.indexOfItem($0) != nil && seen.insert($0).inserted
		}
		next.reloadItems(targets.filter(reloadKeys.contains))
		next.reconfigureItems(targets.filter { !reloadKeys.contains($0) })
		return next
	}

	private func buildSnapshot(
		currentSnapshot: NSDiffableDataSourceSnapshot<CommentFeedSectionKey, CommentFeedCellKey>,
		reconfigureKeys: [CommentFeedCellKey],
		reloadKeys: Set<CommentFeedCellKey>,
		retainedCount: Int?,
		reconfigureAll: Bool
	) -> NSDiffableDataSourceSnapshot<CommentFeedSectionKey, CommentFeedCellKey>? {
		if !reconfigureAll, let retainedCount, retainedCount > 0,
		   currentSnapshot.sectionIdentifiers.contains(.items),
		   currentSnapshot.numberOfItems(inSection: .items) == retainedCount,
		   !usesBlockSections, !currentSnapshot.sectionIdentifiers.contains(where: {
			   if case .block = $0 { return true }
			   return false
		   }),
		   (currentSnapshot.sectionIdentifiers.contains(.header)
				? currentSnapshot.itemIdentifiers(inSection: .header) : []) == orderedHeaderIDs.map({ .header($0) }) {
			if orderedItemIDs.count == retainedCount, reconfigureKeys.isEmpty,
			   config.hasFooter == currentSnapshot.sectionIdentifiers.contains(.footer) { return nil }
			return extending(currentSnapshot, from: retainedCount, reconfigureKeys: reconfigureKeys, reloadKeys: reloadKeys)
		}
		if !reconfigureAll, reconfigureKeys.isEmpty, snapshotStructureMatches(currentSnapshot) {
			return nil
		}
		if !reconfigureAll, !orderedItemIDs.isEmpty,
		   currentSnapshot.sectionIdentifiers.contains(.items) {
			let existingItems = currentSnapshot.itemIdentifiers(inSection: .items)
			if !existingItems.isEmpty, orderedItemIDs.count > existingItems.count,
			   existingItems.first == .item(orderedItemIDs[0]),
			   existingItems.last == .item(orderedItemIDs[existingItems.count - 1]) {
				let headersMatch: Bool
				if usesBlockSections {
					let existingBlocks = currentSnapshot.sectionIdentifiers.compactMap {
						if case .block(let id) = $0 { return id }
						return nil
					}
					headersMatch = !currentSnapshot.sectionIdentifiers.contains(.header) && existingBlocks == orderedHeaderIDs
				} else if orderedHeaderIDs.isEmpty {
					headersMatch = currentSnapshot.sectionIdentifiers.first == .items
				} else {
					headersMatch = currentSnapshot.sectionIdentifiers.contains(.header)
						&& currentSnapshot.itemIdentifiers(inSection: .header) == orderedHeaderIDs.map { .header($0) }
				}
				if headersMatch, zip(existingItems, orderedItemIDs.prefix(existingItems.count)).allSatisfy({ $0 == .item($1) }) {
					return extending(currentSnapshot, from: existingItems.count,
									 reconfigureKeys: reconfigureKeys, reloadKeys: reloadKeys)
				}
			}
		}
		var snapshot = NSDiffableDataSourceSnapshot<CommentFeedSectionKey, CommentFeedCellKey>()
		if usesBlockSections {
			for id in orderedHeaderIDs {
				snapshot.appendSections([.block(id)])
				snapshot.appendItems([.header(id)], toSection: .block(id))
			}
		} else if !orderedHeaderIDs.isEmpty {
			snapshot.appendSections([.header])
			snapshot.appendItems(orderedHeaderIDs.map { .header($0) }, toSection: .header)
		}
		if !orderedItemIDs.isEmpty {
			snapshot.appendSections([.items])
			snapshot.appendItems(orderedItemIDs.map { .item($0) }, toSection: .items)
		} else if config.skeletonCount > 0 {
			snapshot.appendSections([.skeletons])
			snapshot.appendItems((0 ..< config.skeletonCount).map { .skeleton($0) }, toSection: .skeletons)
		}
		if config.hasFooter {
			snapshot.appendSections([.footer])
			snapshot.appendItems([.footer], toSection: .footer)
		}
		var hasReconfigureTargets = false
		if reconfigureAll {
			let existing = Set(currentSnapshot.itemIdentifiers)
			let targets = snapshot.itemIdentifiers.filter { existing.contains($0) }
			if !targets.isEmpty {
				snapshot.reconfigureItems(targets)
				hasReconfigureTargets = true
			}
		} else if !reconfigureKeys.isEmpty {
			let existing = Set(currentSnapshot.itemIdentifiers)
			let valid = Set(snapshot.itemIdentifiers)
			var seen: Set<CommentFeedCellKey> = []
			let targets = reconfigureKeys.filter {
				existing.contains($0) && valid.contains($0) && seen.insert($0).inserted
			}
			if !targets.isEmpty {
				// Reconfiguration must return the same cell. A different registration requires reload.
				snapshot.reloadItems(targets.filter(reloadKeys.contains))
				snapshot.reconfigureItems(targets.filter { !reloadKeys.contains($0) })
				hasReconfigureTargets = true
			}
		}
		if !hasReconfigureTargets,
		   currentSnapshot.sectionIdentifiers == snapshot.sectionIdentifiers,
		   currentSnapshot.itemIdentifiers == snapshot.itemIdentifiers {
			return nil
		}
		return snapshot
	}

	private func resetContentOffsetToTopIfNeeded() {
		let topY = -collectionView.adjustedContentInset.top
		if collectionView.contentOffset.y > topY + 0.5 {
			collectionView.setContentOffset(CGPoint(x: 0, y: topY), animated: false)
		}
	}

	func computeReconfigureKeys(_ input: CommentFeedSnapshotDiffInput) -> [CommentFeedCellKey] {
		if shouldReconfigureAllItems(for: input) {
			var all = orderedHeaderIDs.map { CommentFeedCellKey.header($0) }
			all.append(contentsOf: orderedItemIDs.map { CommentFeedCellKey.item($0) })
			if input.newConfig.hasFooter { all.append(.footer) }
			return all
		}

		var keys: [CommentFeedCellKey] = []
		for id in orderedHeaderIDs {
			if headerByID[id]?.needsUpdate(from: input.oldHeaderByID[id]) == true {
				keys.append(.header(id))
			}
		}
		if !input.retainsRows {
			for id in orderedItemIDs {
				if let previous = input.oldItemByID[id], itemByID[id]?.needsUpdate(from: previous) == true {
					keys.append(.item(id))
				}
			}
		}
		if input.oldConfig.highlightedItemID != input.newConfig.highlightedItemID {
			for targetID in [input.oldConfig.highlightedItemID, input.newConfig.highlightedItemID].compactMap({ $0 }) {
				if itemByID[targetID] != nil { keys.append(.item(targetID)) }
				if headerByID[targetID] != nil { keys.append(.header(targetID)) }
			}
		}
		if input.newConfig.showsItemDividers {
			keys.append(contentsOf: dividerBoundaryReconfigureKeys(oldOrderedIDs: input.oldOrderedIDs))
		}
		if input.newConfig.hasFooter,
		   input.newConfig.footerFingerprint == nil
			|| input.oldConfig.footerFingerprint != input.newConfig.footerFingerprint {
			keys.append(.footer)
		}
		return keys
	}

	private func shouldReconfigureAllItems(for input: CommentFeedSnapshotDiffInput) -> Bool {
		input.oldEnv != input.newEnv
			|| input.oldConfig.showsItemDividers != input.newConfig.showsItemDividers
			|| input.oldConfig.dividerLeadingInset != input.newConfig.dividerLeadingInset
			|| (input.newConfig.showsItemDividers && input.oldConfig.itemSpacing != input.newConfig.itemSpacing)
	}

	private func dividerBoundaryReconfigureKeys(oldOrderedIDs: [AnyHashableSendable]) -> [CommentFeedCellKey] {
		var keys: [CommentFeedCellKey] = []
		if oldOrderedIDs.first != orderedItemIDs.first {
			if let oldFirst = oldOrderedIDs.first { keys.append(.item(oldFirst)) }
			if let newFirst = orderedItemIDs.first { keys.append(.item(newFirst)) }
		}
		if oldOrderedIDs.last != orderedItemIDs.last {
			if let oldLast = oldOrderedIDs.last { keys.append(.item(oldLast)) }
			if let newLast = orderedItemIDs.last { keys.append(.item(newLast)) }
		}
		return keys
	}

	func layoutMetricsChanged(old: UIKitCommentFeedConfiguration, new: UIKitCommentFeedConfiguration) -> Bool {
		old.bottomClearance != new.bottomClearance
			|| old.horizontalInset != new.horizontalInset
			|| old.topInset != new.topInset
			|| old.itemSpacing != new.itemSpacing
			|| old.headerSpacing != new.headerSpacing
			|| old.maxContentWidth != new.maxContentWidth
			|| old.showsItemDividers != new.showsItemDividers
	}
}

private extension UIKitCommentFeedViewController {
	func blockHeight(_ id: AnyHashableSendable, width: CGFloat) -> CGFloat {
		guard let estimate = headerByID[id]?.estimatedHeight else { return 64 }
		let size = traitCollection.preferredContentSizeCategory
		if let cached = blockHeights[id], cached.width == width, cached.size == size { return cached.height }
		let height = max(1, ceil(estimate(width)))
		blockHeights[id] = (width, size, height)
		return height
	}

	func makeSectionLayout(
		_ sectionKey: CommentFeedSectionKey,
		effectiveWidth: CGFloat,
		isFirst: Bool,
		isLast: Bool
	) -> NSCollectionLayoutSection {
		let sideInset = resolvedSideInset(for: effectiveWidth)
		let estimatedHeight: CGFloat = switch sectionKey {
		case .header: 64
		case .block(let id): blockHeight(id, width: max(1, effectiveWidth - 2 * sideInset))
		case .items: 132
		case .skeletons: 112
		case .footer: 80
		}
		let itemSize = NSCollectionLayoutSize(
			widthDimension: .fractionalWidth(1),
			heightDimension: .estimated(estimatedHeight)
		)
		let group = NSCollectionLayoutGroup.horizontal(
			layoutSize: itemSize,
			subitems: [NSCollectionLayoutItem(layoutSize: itemSize)]
		)
		let section = NSCollectionLayoutSection(group: group)
		section.interGroupSpacing = sectionSpacing(for: sectionKey)
		let top = isFirst ? config.topInset : 0
		let bottom = sectionBottomInset(for: sectionKey, isLast: isLast)
		section.contentInsets = NSDirectionalEdgeInsets(
			top: top, leading: sideInset, bottom: bottom, trailing: sideInset
		)
		return section
	}

	func sectionSpacing(for sectionKey: CommentFeedSectionKey) -> CGFloat {
		switch sectionKey {
		case .header, .block: config.headerSpacing
		case .items: config.showsItemDividers ? 0 : config.itemSpacing
		case .skeletons: config.itemSpacing
		case .footer: 0
		}
	}

	func sectionBottomInset(for sectionKey: CommentFeedSectionKey, isLast: Bool) -> CGFloat {
		let clearance = isLast ? max(0, config.bottomClearance) : 0
		guard !isLast else { return clearance }
		return switch sectionKey {
		case .header, .block: config.headerSpacing
		case .items, .skeletons: config.itemSpacing
		case .footer: 0
		}
	}

	func resolvedSideInset(for effectiveWidth: CGFloat) -> CGFloat {
		let horizontal = max(0, config.horizontalInset)
		guard let maxWidth = config.maxContentWidth, maxWidth.isFinite, maxWidth > 0 else {
			return horizontal
		}
		let column = max(1, min(effectiveWidth - horizontal * 2, maxWidth))
		return max(horizontal, ((effectiveWidth - column) / 2).rounded(.down))
	}

}

extension UIKitCommentFeedViewController {
	func configureNativeCell(_ cell: UICollectionViewCell, for key: CommentFeedCellKey) {
		cell.backgroundColor = .clear
		cell.contentView.backgroundColor = .clear
		cell.clipsToBounds = false
		cell.contentView.clipsToBounds = false

		let isItem: Bool
		let nativeItem: UIKitCommentFeedItem?
		switch key {
		case .header(let id): isItem = false; nativeItem = headerByID[id]
		case .item(let id): isItem = true; nativeItem = itemByID[id]
		case .footer, .skeleton: isItem = false; nativeItem = nil
		}
		guard let nativeItem else {
			if case .footer = key, let nativeFooter = config.nativeFooter {
				cell.contentConfiguration = NativeCommentChromeConfiguration(makeView: nativeFooter)
			} else {
				cell.contentConfiguration = nil
			}
			return
		}
		let row: CommentRowView
		switch nativeItem.content {
		case .indexed:
			guard let makeRow = config.rows?.makeRow, let comment = nativeItem.comment else { return }
			row = makeRow(comment)
		case .row(let makeRow):
			row = makeRow()
		case .view(let makeView, let updateView):
			guard isItem else {
				cell.contentConfiguration = NativeCommentChromeConfiguration(updateView: updateView, makeView: makeView)
				return
			}
			let highlighted = config.highlightedItemID == nativeItem.id
			let dividers = config.showsItemDividers
			let gap: CGFloat = config.itemSpacing <= 10 ? 8 : 10
			let top = dividers && nativeItem.id != orderedItemIDs.first ? gap : 0
			let bottom = dividers && nativeItem.id != orderedItemIDs.last ? gap : 0
			let inset = config.dividerLeadingInset
			let scale = max(1, hostEnvironment.snapshot.displayScale)
			cell.contentConfiguration = NativeCommentChromeConfiguration(makeView: {
				let view = makeView()
				guard highlighted || top > 0 || bottom > 0 else { return view }
				return Self.decorate(view, highlighted: highlighted, top: top, bottom: bottom,
									 dividerInset: inset, pixel: 1 / scale)
			})
			return
		}
		let gap: CGFloat = config.itemSpacing <= 10 ? 10 : 14
		let usesDividers = isItem && config.showsItemDividers
		let divider = usesDividers && nativeItem.id != orderedItemIDs.last
		cell.contentConfiguration = NativeCommentCellConfiguration(
			row: row,
			openURL: { [weak self] url in
				if let action = self?.hostEnvironment.openURL { action(url) }
				else { UIApplication.shared.open(url) }
			},
			openProfile: { [weak self] mid in
				(self?.parent as? CommentFeedPageController)?.collapseComposerUnconditionally()
				if Int(row.comment.member.mid) == mid {
					UserSpaceSeedCache.seedProfile(
						mid: mid, name: row.comment.member.uname, face: row.comment.member.avatar
					)
				}
				self?.hostEnvironment.coordinator?.navigate(to: .userSpace(mid))
			},
			interactionState: rowInteractionState,
			highlighted: config.highlightedItemID == nativeItem.id,
			divider: divider, dividerInset: config.dividerLeadingInset,
			topInset: usesDividers && nativeItem.id != orderedItemIDs.first ? gap : 0,
			bottomInset: divider ? gap : 0,
			initialWidth: currentColumnWidth
		)
	}

	private static func decorate(_ view: UIView, highlighted: Bool, top: CGFloat, bottom: CGFloat,
								 dividerInset: CGFloat, pixel: CGFloat) -> UIView {
		let container = UIView()
		view.translatesAutoresizingMaskIntoConstraints = false
		container.addSubview(view)
		NSLayoutConstraint.activate([
			view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
			view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
			view.topAnchor.constraint(equalTo: container.topAnchor, constant: top),
		])
		if highlighted {
			let fill = UIView()
			fill.translatesAutoresizingMaskIntoConstraints = false
			fill.isUserInteractionEnabled = false
			fill.backgroundColor = UIColor.biliAccent.withAlphaComponent(0.14)
			fill.layer.cornerRadius = AppRadius.control
			fill.layer.cornerCurve = .continuous
			container.insertSubview(fill, belowSubview: view)
			NSLayoutConstraint.activate([
				fill.topAnchor.constraint(equalTo: view.topAnchor, constant: -6),
				fill.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: 6),
				fill.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: -6),
				fill.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: 6),
			])
		}
		if bottom > 0 {
			let line = UIView()
			line.translatesAutoresizingMaskIntoConstraints = false
			line.isUserInteractionEnabled = false
			line.backgroundColor = .separator
			line.alpha = 0.45
			container.addSubview(line)
			NSLayoutConstraint.activate([
				line.topAnchor.constraint(equalTo: view.bottomAnchor, constant: bottom),
				line.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: dividerInset),
				line.trailingAnchor.constraint(equalTo: container.trailingAnchor),
				line.heightAnchor.constraint(equalToConstant: pixel),
				line.bottomAnchor.constraint(equalTo: container.bottomAnchor),
			])
		} else {
			view.bottomAnchor.constraint(equalTo: container.bottomAnchor).isActive = true
		}
		return container
	}
}

@MainActor
final class UIKitCommentFeedCell: UICollectionViewCell {
	private static let sizingLog = Logger(subsystem: "com.swiftpili.app", category: "CommentFeedSizing")

	override init(frame: CGRect) {
		super.init(frame: frame)
		// Both native configurations ignore UICellConfigurationState. The feed supplies highlight
		// changes explicitly and the mounted content observes its own traits and model updates.
		automaticallyUpdatesContentConfiguration = false
	}

	required init?(coder: NSCoder) {
		super.init(coder: coder)
		automaticallyUpdatesContentConfiguration = false
	}

	var row: NativeCommentRow? {
		contentView as? NativeCommentRow
			?? contentView.subviews.lazy.compactMap { $0 as? NativeCommentRow }.first
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		row?.prepareMediaForReuse()
	}

	override func preferredLayoutAttributesFitting(
		_ layoutAttributes: UICollectionViewLayoutAttributes
	) -> UICollectionViewLayoutAttributes {
		guard contentConfiguration is NativeCommentCellConfiguration
			|| contentConfiguration is NativeCommentChromeConfiguration else {
			return super.preferredLayoutAttributesFitting(layoutAttributes)
		}

		// The section owns the width. Measure the native content directly so the
		// collection view never receives an invalid Auto Layout fitting result.
		let width = layoutAttributes.size.width
		guard width.isFinite, width > 1 else { return layoutAttributes }
		let height = row?.fittedSize(for: width).height ?? contentView.systemLayoutSizeFitting(
			CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
			withHorizontalFittingPriority: .required,
			verticalFittingPriority: .fittingSizeLevel
		).height
		guard height.isFinite, height > 0, height < UIView.layoutFittingExpandedSize.height else {
			Self.sizingLog.error("Invalid comment cell height \(height) at width \(width)")
			return layoutAttributes
		}
		let scale = max(1, traitCollection.displayScale)
		layoutAttributes.size.height = ceil(height * scale) / scale
		return layoutAttributes
	}
}

extension UIKitCommentFeedViewController: CommentRowRelayoutHost {
	func reconfigureCommentCells(at indexPaths: [IndexPath]) {
		guard let dataSource else { return }
		var snapshot = dataSource.snapshot()
		var seen: Set<CommentFeedCellKey> = []
		let keys = indexPaths.compactMap { dataSource.itemIdentifier(for: $0) }
			.filter { snapshot.indexOfItem($0) != nil && seen.insert($0).inserted }
		guard !keys.isEmpty else { return }
		performWithoutLayoutAnimations {
			snapshot.reconfigureItems(keys)
			dataSource.apply(snapshot, animatingDifferences: false)
			collectionView.layoutIfNeeded()
		}
	}

	func invalidateCommentHeights(at indexPaths: [IndexPath]) {
		let valid = Array(Set(indexPaths.filter {
			$0.section >= 0 && $0.section < collectionView.numberOfSections
				&& $0.item >= 0 && $0.item < collectionView.numberOfItems(inSection: $0.section)
		}))
		guard !valid.isEmpty else { return }
		let context = UICollectionViewLayoutInvalidationContext()
		context.invalidateItems(at: valid)
		performWithoutLayoutAnimations {
			collectionView.collectionViewLayout.invalidateLayout(with: context)
		}
	}
}

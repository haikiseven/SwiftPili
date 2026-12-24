import UIKit

extension HomeFeedCollectionViewController {
	private struct CellRegistrations {
		let hero: UICollectionView.CellRegistration<HomeHeroFeedCell, HomeFeedItemData>
		let grid: UICollectionView.CellRegistration<UIKitGridVideoCell, HomeFeedItemData>
		let row: UICollectionView.CellRegistration<UIKitRowVideoCell, HomeFeedItemData>
		let skeletonHero: UICollectionView.CellRegistration<HomeHeroPlaceholderCell, Int>
		let skeletonGrid: UICollectionView.CellRegistration<UIKitGridSkeletonCell, Int>
		let skeletonRow: UICollectionView.CellRegistration<UIKitRowSkeletonCell, Int>
	}

	func configureDataSource() {
		let registrations = makeCellRegistrations()
		let headerReg = UICollectionView.SupplementaryRegistration<UIKitFeedSectionHeaderView>(
			elementKind: UICollectionView.elementKindSectionHeader
		) { view, _, _ in
			view.configure(title: String(localized: "Previously loaded recommendations"),
						   showsDivider: false, weight: .semibold,
						   topPadding: AppSpacing.l, bottomPadding: AppSpacing.m)
		}

		let source = UICollectionViewDiffableDataSource<HomeFeedSectionKey, HomeFeedCellKey>(
			collectionView: collectionView
		) { [weak self] collectionView, indexPath, cellKey in
			self?.dequeueCell(
				in: collectionView,
				at: indexPath,
				for: cellKey,
				registrations: registrations
			)
		}

		source.supplementaryViewProvider = { collectionView, kind, indexPath in
			guard kind == UICollectionView.elementKindSectionHeader else { return nil }
			return collectionView.dequeueConfiguredReusableSupplementary(
				using: headerReg,
				for: indexPath
			)
		}
		dataSource = source
	}

	private func makeCellRegistrations() -> CellRegistrations {
		let heroReg = UICollectionView.CellRegistration<HomeHeroFeedCell, HomeFeedItemData>(
			handler: { [weak self] cell, _, item in
				guard let self else { return }
				let resolvedBadge: String = if let badge = item.achievementBadge, !badge.isEmpty {
					badge
				} else {
					heroBadge
				}
				cell.configure(
					item: item,
					badgeText: resolvedBadge,
					isWide: heroUsesWideRow,
					divided: divided,
					containerWidth: feedWidth,
					gutter: margins.spacing,
					paneWidth: coverPane(feedWidth),
					coverPresentation: coverPresentation
				)
			}
		)
		let gridReg = UICollectionView.CellRegistration<UIKitGridVideoCell, HomeFeedItemData>(
			handler: { [weak self] cell, path, item in
				guard let self else { return }
				cell.configure(UIKitGridVideoCell.Model(
					title: item.title,
					sources: item.sources,
					duration: item.duration,
					ownerName: item.ownerName,
					viewCount: item.viewCount,
					achievementBadge: item.achievementBadge,
					editorialNote: item.editorialNote,
					columnWidth: activeColumnWidth(path),
					coverPresentation: coverPresentation
				))
			}
		)
		let rowReg = UICollectionView.CellRegistration<UIKitRowVideoCell, HomeFeedItemData>(
			handler: { [weak self] cell, path, item in
				guard let self else { return }
				cell.configure(UIKitRowVideoCell.Model(
					style: .feed,
					title: item.title,
					sources: item.sources,
					duration: item.duration,
					subtitle: .metaLine(ownerName: item.ownerName, viewCount: item.viewCount),
					footer: item.editorialNote.map { .text($0) } ?? .none,
					rank: item.rank,
					statusBadge: item.achievementBadge,
					statusBadgeStyle: item.achievementBadge != nil ? .accent : .neutral,
					columnWidth: activeColumnWidth(path),
					coverPresentation: coverPresentation
				))
			}
		)
		let skeletons = makeSkeletonRegistrations()
		return CellRegistrations(
			hero: heroReg,
			grid: gridReg,
			row: rowReg,
			skeletonHero: skeletons.hero,
			skeletonGrid: skeletons.grid,
			skeletonRow: skeletons.row
		)
	}

	private struct SkeletonRegistrations {
		let hero: UICollectionView.CellRegistration<HomeHeroPlaceholderCell, Int>
		let grid: UICollectionView.CellRegistration<UIKitGridSkeletonCell, Int>
		let row: UICollectionView.CellRegistration<UIKitRowSkeletonCell, Int>
	}

	private func makeSkeletonRegistrations() -> SkeletonRegistrations {
		let skHeroReg = UICollectionView.CellRegistration<HomeHeroPlaceholderCell, Int>(
			handler: { [weak self] cell, _, _ in
				guard let self else { return }
				cell.configure(width: feedWidth, wide: heroUsesWideRow, divided: divided, gap: margins.spacing, paneWidth: coverPane(feedWidth))
			}
		)
		let skGridReg = UICollectionView.CellRegistration<UIKitGridSkeletonCell, Int>(
			handler: { [weak self] cell, path, index in
				guard let self else { return }
				cell.configure(
					columnWidth: activeColumnWidth(path),
					coverPresentation: coverPresentation,
					accessibilityLabel: index == 0 && !placeholderLabel.isEmpty ? placeholderLabel : nil
				)
			}
		)
		let skRowReg = UICollectionView.CellRegistration<UIKitRowSkeletonCell, Int>(
			handler: { [weak self] cell, path, index in
				guard let self else { return }
				cell.configure(
					style: .feed,
					columnWidth: activeColumnWidth(path),
					coverPresentation: coverPresentation,
					accessibilityLabel: index == 0 && !placeholderLabel.isEmpty ? placeholderLabel : nil
				)
			}
		)
		return SkeletonRegistrations(hero: skHeroReg, grid: skGridReg, row: skRowReg)
	}

	private func dequeueCell(
		in collectionView: UICollectionView,
		at indexPath: IndexPath,
		for cellKey: HomeFeedCellKey,
		registrations: CellRegistrations
	) -> UICollectionViewCell? {
		switch cellKey {
		case .hero(let id):
			guard let item = itemByID[id] else { return nil }
			return collectionView.dequeueConfiguredReusableCell(
				using: registrations.hero,
				for: indexPath,
				item: item
			)
		case .gridCard(let id):
			guard let item = itemByID[id] else { return nil }
			return collectionView.dequeueConfiguredReusableCell(
				using: registrations.grid,
				for: indexPath,
				item: item
			)
		case .rowCard(let id):
			guard let item = itemByID[id] else { return nil }
			return collectionView.dequeueConfiguredReusableCell(
				using: registrations.row,
				for: indexPath,
				item: item
			)
		case .skeletonHero:
			return collectionView.dequeueConfiguredReusableCell(
				using: registrations.skeletonHero,
				for: indexPath,
				item: 0
			)
		case .skeletonGrid(let index):
			return collectionView.dequeueConfiguredReusableCell(
				using: registrations.skeletonGrid,
				for: indexPath,
				item: index
			)
		case .skeletonRow(let index):
			return collectionView.dequeueConfiguredReusableCell(
				using: registrations.skeletonRow,
				for: indexPath,
				item: index
			)
		}
	}

	func makeHomeLayout() -> UICollectionViewCompositionalLayout {
		UICollectionViewCompositionalLayout { [weak self] sectionIndex, environment in
			guard let self else { return nil }
			let sections = currentSections
			guard sectionIndex < sections.count else { return nil }
			let sectionKey = sections[sectionIndex]
			let isLast = sectionIndex == sections.count - 1
			let effectiveWidth = environment.container.effectiveContentSize.width
			let contentWidth = margins.homeWidth(effectiveWidth - layoutHorizontalInset * 2)

			switch sectionKey {
			case .hero, .skeletonHero:
				return makeHeroLayoutSection(contentWidth: contentWidth)
			case .feed(let generationID):
				let showsHeader = generationID != balancedSections.first?.id
				return makeCardsLayoutSection(
					contentWidth: contentWidth,
					traitCollection: environment.traitCollection,
					showsHeader: showsHeader,
					isLast: isLast
				)
			case .skeletonCards:
				return makeCardsLayoutSection(
					contentWidth: contentWidth,
					traitCollection: environment.traitCollection,
					showsHeader: false,
					isLast: true
				)
			}
		}
	}

	private func makeHeroLayoutSection(contentWidth: CGFloat) -> NSCollectionLayoutSection {
		let isWide = usesWideHero(width: contentWidth)
		let coverFraction = isWide ? HomeHeroLayoutMetrics.wideCoverFraction(width: contentWidth, divided: divided, gutter: margins.spacing) : 1.0
		let coverWidth = isWide ? (coverPane(contentWidth) ?? contentWidth * coverFraction) : contentWidth
		let estimatedHeight = max(1, (coverWidth * 9 / 16).rounded())
		let size = NSCollectionLayoutSize(
			widthDimension: .fractionalWidth(1.0),
			heightDimension: .estimated(estimatedHeight)
		)
		let item = NSCollectionLayoutItem(layoutSize: size)
		let group = NSCollectionLayoutGroup.horizontal(layoutSize: size, subitems: [item])
		let section = NSCollectionLayoutSection(group: group)
		section.contentInsets = NSDirectionalEdgeInsets(
			top: topInset,
			leading: leadingInset,
			bottom: isWide ? HomeHeroLayoutMetrics.heroToFeedSpacing : AppSpacing.l,
			trailing: trailingInset
		)
		return section
	}

	private func makeCardsLayoutSection(
		contentWidth: CGFloat,
		traitCollection: UITraitCollection,
		showsHeader: Bool,
		isLast: Bool
	) -> NSCollectionLayoutSection {
		let count = columns(for: contentWidth)
		let widths = (0..<count).map { margins.homeColumn(width: contentWidth, count: count, item: $0, rtl: rtl) }
		let colWidth = widths.max() ?? 1
		let isRegular = traitCollection.horizontalSizeClass == .regular
		let gridTextHeight = UIKitGridVideoCell.captionHeight(traits: traitCollection)
		let estimatedHeight: CGFloat = if layoutMode == .grid {
			coverPresentation.height(forWidth: max(1, colWidth)) + gridTextHeight
		} else {
			coverPresentation.height(
				forWidth: RowCardMetrics.coverWidth(columnWidth: colWidth, isRegularWidth: isRegular)
			)
		}

		// A cached estimated height from the expanded display can outlive a fold.
		// Plain cards have a two-line title slot and one metadata line.
		let fixedGrid = layoutMode == .grid && !hasGridEditorialNotes
			&& !traitCollection.preferredContentSizeCategory.isAccessibilityCategory
		let height = max(60, ceil(estimatedHeight))
		let splitRow = divided && count.isMultiple(of: 2)
		let itemSize = NSCollectionLayoutSize(
			widthDimension: splitRow ? .absolute(colWidth) : .fractionalWidth(1.0 / CGFloat(count)),
			heightDimension: fixedGrid ? .absolute(height) : .uniformAcrossSiblings(estimate: height)
		)
		let groupSize = NSCollectionLayoutSize(
			widthDimension: .fractionalWidth(1.0),
			heightDimension: fixedGrid ? .absolute(height) : .estimated(height)
		)
		let group: NSCollectionLayoutGroup
		if splitRow {
			// Keep all cells siblings so the taller side sets the row height.
			let items = widths.enumerated().map { index, width in
				let gap = index == count - 1 ? 0 : (index == count / 2 - 1 ? margins.spacing : AppSpacing.column)
				let size = NSCollectionLayoutSize(widthDimension: .absolute(width), heightDimension: itemSize.heightDimension)
				let item = NSCollectionLayoutItem(layoutSize: size)
				item.edgeSpacing = NSCollectionLayoutEdgeSpacing(leading: nil, top: nil, trailing: .fixed(gap), bottom: nil)
				return item
			}
			group = .horizontal(layoutSize: groupSize, subitems: items)
		} else {
			group = .horizontal(layoutSize: groupSize, repeatingSubitem: NSCollectionLayoutItem(layoutSize: itemSize), count: count)
			group.interItemSpacing = .fixed(margins.spacing)
		}

		let section = NSCollectionLayoutSection(group: group)
		section.interGroupSpacing = layoutMode == .grid
			? UIKitFeedLayoutMetrics.gridRowSpacing
			: UIKitFeedLayoutMetrics.listRowSpacing
		section.contentInsets = NSDirectionalEdgeInsets(
			top: !showsHero && !showsHeader ? topInset : 0,
			leading: leadingInset,
			bottom: isLast ? UIKitFeedLayoutMetrics.bottomInset : UIKitFeedLayoutMetrics.gridRowSpacing,
			trailing: trailingInset
		)

		if showsHeader {
			let headerSize = NSCollectionLayoutSize(
				widthDimension: .fractionalWidth(1.0),
				heightDimension: .estimated(40)
			)
			let header = NSCollectionLayoutBoundarySupplementaryItem(
				layoutSize: headerSize,
				elementKind: UICollectionView.elementKindSectionHeader,
				alignment: .top
			)
			section.boundarySupplementaryItems = [header]
		}
		return section
	}

	func rebuildIndexCaches() {
		let trace = FeedPerformanceSignposts.start("HomeIndexes")
		defer { FeedPerformanceSignposts.finish("HomeIndexes", trace) }
		balancedSections = VideoFeedSection.balanced(
			rawSections,
			columnCount: activeColumnCount,
			reserveLeadingHero: showsHero
		)
		var map: [HomeFeedItemIdentifier: HomeFeedItemData] = [:]
		var ordered: [HomeFeedItemIdentifier] = []
		var indices: [HomeFeedItemIdentifier: Int] = [:]
		var foundEditorialNote = false
		for section in balancedSections {
			for item in section.items {
				map[item.id] = item
				indices[item.id] = ordered.count
				ordered.append(item.id)
				if !foundEditorialNote, let note = item.editorialNote, !note.isEmpty {
					foundEditorialNote = true
				}
			}
		}
		itemByID = map
		orderedItemIDs = ordered
		itemIndexByID = indices
		hasGridEditorialNotes = foundEditorialNote
	}

	func applySnapshot(
		reconfigureItemIDs: Set<HomeFeedItemIdentifier>,
		reconfigureSkeletons: Bool = false
	) {
		guard let dataSource else { return }
		var snapshot = NSDiffableDataSourceSnapshot<HomeFeedSectionKey, HomeFeedCellKey>()
		let trace = FeedPerformanceSignposts.start("HomeSnapshot")
		defer { FeedPerformanceSignposts.finish("HomeSnapshot", trace) }

		if orderedItemIDs.isEmpty {
			if placeholderCount > 0 {
				if showsHero {
					snapshot.appendSections([.skeletonHero])
					snapshot.appendItems([.skeletonHero], toSection: .skeletonHero)
				}
				snapshot.appendSections([.skeletonCards])
				let count = min(placeholderCount, 6)
				let cardKeys: [HomeFeedCellKey] = (0..<count).map { index in
					layoutMode == .grid ? .skeletonGrid(index) : .skeletonRow(index)
				}
				snapshot.appendItems(cardKeys, toSection: .skeletonCards)
				if reconfigureSkeletons {
					snapshot.reconfigureItems(snapshot.itemIdentifiers)
				}
			}
			lastReconfiguredWidth = currentContentWidth
			currentSections = snapshot.sectionIdentifiers
			dataSource.apply(snapshot, animatingDifferences: false)
			return
		}

		if showsHero, let leadID = orderedItemIDs.first {
			snapshot.appendSections([.hero])
			snapshot.appendItems([.hero(leadID)], toSection: .hero)
		}

		let firstSectionID = balancedSections.first?.id
		for section in balancedSections {
			let slice = showsHero && section.id == firstSectionID
				? Array(section.items.dropFirst())
				: section.items
			guard !slice.isEmpty else { continue }
			let sectionKey = HomeFeedSectionKey.feed(section.id)
			snapshot.appendSections([sectionKey])
			let cellKeys: [HomeFeedCellKey] = slice.map { item in
				layoutMode == .grid ? .gridCard(item.id) : .rowCard(item.id)
			}
			snapshot.appendItems(cellKeys, toSection: sectionKey)
		}

		reconfigureItems(reconfigureItemIDs, in: &snapshot)
		let wasPlaceholderOrEmpty = currentSections.allSatisfy { $0 == .skeletonHero || $0 == .skeletonCards }
		lastReconfiguredWidth = currentContentWidth
		currentSections = snapshot.sectionIdentifiers
		applyContentRevealTransitionIfNeeded(wasPlaceholderOrEmpty: wasPlaceholderOrEmpty, hasContent: true)
		dataSource.apply(snapshot, animatingDifferences: false)
	}

	private func reconfigureItems(
		_ ids: Set<HomeFeedItemIdentifier>,
		in snapshot: inout NSDiffableDataSourceSnapshot<HomeFeedSectionKey, HomeFeedCellKey>
	) {
		guard !ids.isEmpty else { return }
		let validKeys = Set(snapshot.itemIdentifiers)
		let targets = ids.compactMap { id -> HomeFeedCellKey? in
			if showsHero && id == orderedItemIDs.first {
				let heroKey = HomeFeedCellKey.hero(id)
				return validKeys.contains(heroKey) ? heroKey : nil
			}
			let cardKey: HomeFeedCellKey = layoutMode == .grid ? .gridCard(id) : .rowCard(id)
			return validKeys.contains(cardKey) ? cardKey : nil
		}
		if !targets.isEmpty {
			snapshot.reconfigureItems(targets)
		}
	}
}

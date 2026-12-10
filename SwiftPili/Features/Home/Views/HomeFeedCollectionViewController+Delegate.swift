import UIKit

extension HomeFeedCollectionViewController {
    override func didSelectItem(at indexPath: IndexPath) {
        guard let itemID = itemIdentifier(at: indexPath),
              let target = itemByID[itemID]?.routeTarget else {
            return
        }
        onSelectVideo(target)
    }

    override func shouldSelectItem(at indexPath: IndexPath) -> Bool {
        itemIdentifier(at: indexPath) != nil
    }

    override func willDisplayItem(at indexPath: IndexPath) {
        guard let itemID = itemIdentifier(at: indexPath),
              let index = itemIndexByID[itemID] else {
            return
        }
        let key = PaginationTriggerKey(count: orderedItemIDs.count, lastID: orderedItemIDs.last)
        triggerNearEndPaginationIfNeeded(
            index: index,
            totalCount: orderedItemIDs.count,
            key: key,
            action: onLastAppear
        )
    }

    @objc func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first,
              let itemID = itemIdentifier(at: indexPath),
              let item = itemByID[itemID] else {
            return nil
        }
        let aid = item.resolvedAID
        let bvid = item.resolvedBVID
        let metadata = VideoCardFilterMetadataStore.shared.lookup(aid: aid, bvid: bvid)
        let resolvedName = item.ownerName.isEmpty ? (metadata?.ownerName ?? "") : item.ownerName
        let target = VideoCardContextMenuTarget(
            aid: aid ?? metadata?.aid,
            bvid: bvid ?? metadata?.bvid,
            title: item.title,
            ownerMid: item.ownerMid ?? metadata?.ownerMid,
            ownerName: resolvedName,
            ownerFace: item.ownerFace ?? metadata?.ownerFace
        )
        return VideoCardContextMenuBuilder.configuration(for: target)
    }

    @objc func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        highlightPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        makeContextMenuTargetedPreview(in: collectionView, at: indexPath)
    }

    @objc func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        dismissalPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        makeContextMenuTargetedPreview(in: collectionView, at: indexPath)
    }

    private func makeContextMenuTargetedPreview(
        in collectionView: UICollectionView,
        at indexPath: IndexPath
    ) -> UITargetedPreview? {
        guard let cell = collectionView.cellForItem(at: indexPath) else { return nil }
        let previewView: UIView
        let cornerRadius: CGFloat
        if let gridCell = cell as? UIKitGridVideoCell {
            gridCell.resetHighlightForContextMenu()
            previewView = gridCell.contextMenuPreviewView
            cornerRadius = gridCell.contextMenuPreviewCornerRadius
        } else if let heroCell = cell as? HomeHeroFeedCell {
            previewView = heroCell.contextMenuPreviewView
            cornerRadius = heroCell.contextMenuPreviewCornerRadius
        } else if let rowCell = cell as? UIKitRowVideoCell {
            previewView = rowCell.contextMenuPreviewView
            cornerRadius = rowCell.contextMenuPreviewCornerRadius
        } else {
            return nil
        }
        guard previewView.window != nil, previewView.bounds.width > 1, previewView.bounds.height > 1 else {
            return nil
        }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(
            roundedRect: previewView.bounds,
            cornerRadius: cornerRadius
        )
        return UITargetedPreview(view: previewView, parameters: parameters)
    }

    private func itemIdentifier(at indexPath: IndexPath) -> HomeFeedItemIdentifier? {
        guard let cellKey = dataSource?.itemIdentifier(for: indexPath) else { return nil }
        switch cellKey {
        case .hero(let id), .gridCard(let id), .rowCard(let id):
            return id
        case .skeletonHero, .skeletonGrid, .skeletonRow:
            return nil
        }
    }
}

// MARK: - UICollectionViewDataSourcePrefetching

extension HomeFeedCollectionViewController: UICollectionViewDataSourcePrefetching {
    func collectionView(
        _ collectionView: UICollectionView,
        prefetchItemsAt indexPaths: [IndexPath]
    ) {
        prefetchCoordinator.prefetch(at: indexPaths) { [weak self] indexPath in
            self?.coverRequest(for: indexPath)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        cancelPrefetchingForItemsAt indexPaths: [IndexPath]
    ) {
        prefetchCoordinator.cancelPrefetching(at: indexPaths)
    }

    private func coverRequest(for indexPath: IndexPath) -> UIKitCoverPipeline.CoverRequest? {
        guard let cellKey = dataSource?.itemIdentifier(for: indexPath) else { return nil }
        switch cellKey {
        case .hero(let id):
            guard let item = itemByID[id] else { return nil }
            let heroPresentation = CoverPresentation(
                aspect: .sixteenByNine,
                display: coverPresentation.display
            )
            let drawnBox = HomeHeroLayoutMetrics.coverBoxSize(
                containerWidth: currentContentWidth,
                isWide: heroUsesWideRow,
                presentation: heroPresentation
            )
            return UIKitCoverPipeline.request(
                sources: item.sources,
                drawnBox: drawnBox,
                presentation: heroPresentation,
                scale: traitCollection.displayScale
            )
        case .gridCard(let id):
            guard let item = itemByID[id] else { return nil }
            return UIKitCoverPipeline.request(
                sources: item.sources,
                drawnBox: coverPresentation.size(width: max(1, activeColumnWidth)),
                presentation: coverPresentation,
                scale: traitCollection.displayScale
            )
        case .rowCard(let id):
            guard let item = itemByID[id] else { return nil }
            let isRegular = traitCollection.horizontalSizeClass == .regular
            let coverWidth = RowCardMetrics.coverWidth(
                columnWidth: activeColumnWidth,
                isRegularWidth: isRegular
            )
            return UIKitCoverPipeline.request(
                sources: item.sources,
                drawnBox: coverPresentation.size(width: max(1, coverWidth)),
                presentation: coverPresentation,
                scale: traitCollection.displayScale
            )
        case .skeletonHero, .skeletonGrid, .skeletonRow:
            return nil
        }
    }
}

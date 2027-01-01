import UIKit

@MainActor
struct FavoritesPageState {
	let viewModel: FavoritesViewModel
	let coordinator: AppCoordinator
	let authManager: AuthManager
	let accountManager: AccountManager

	let accent = AccentStore.shared.uiSemanticAccent
	let selectedTab: FavoritesViewModel.FolderTab
	let isSearchMode: Bool
	let activeSearchKeyword: String?
	let folderRows: [FavoriteFolderRowData]
	let folderState: LibraryPageState
	let searchSections: [MineLibraryRowSection]
	let searchState: LibraryPageState
	let isMutating: Bool
	let previewGeneration: UInt64
	let notice: ToastMessage?
	let errorText: String?

	init(
		viewModel: FavoritesViewModel,
		coordinator: AppCoordinator,
		authManager: AuthManager,
		accountManager: AccountManager
	) {
		self.viewModel = viewModel
		self.coordinator = coordinator
		self.authManager = authManager
		self.accountManager = accountManager

		selectedTab = viewModel.selectedTab
		isSearchMode = viewModel.isSearchMode
		activeSearchKeyword = viewModel.activeSearchKeyword
		folderRows = isSearchMode || viewModel.needsLogin ? [] : viewModel.folderRows
		folderState = viewModel.needsLogin ? .loginRequired : .favorites(
			tab: viewModel.selectedTab,
			isEmpty: viewModel.activeFolders.isEmpty,
			initial: viewModel.showsInitialPlaceholder,
			error: viewModel.activeLoadError
		)
		searchSections = !isSearchMode || viewModel.needsLogin ? [] : Self.makeSearchSections(items: viewModel.searchResults)
		searchState = viewModel.needsLogin ? .loginRequired : .favoriteSearch(
			keyword: viewModel.activeSearchKeyword ?? "",
			isEmpty: viewModel.searchResults.isEmpty,
			initial: viewModel.showsSearchInitialPlaceholder,
			loadingMore: viewModel.isLoadingMoreSearch,
			error: viewModel.searchError
		)
		isMutating = viewModel.isMutating
		previewGeneration = viewModel.previewGeneration
		notice = viewModel.notice
		errorText = viewModel.errorText
	}

	func makeFolderConfig(
		onEdit: @escaping (FavoriteFolderResult.FavoriteFolder) -> Void,
		onUnsubscribe: @escaping (FavoriteFolderResult.FavoriteFolder) -> Void,
		onDelete: @escaping (FavoriteFolderResult.FavoriteFolder) -> Void
	) -> FavoritesCollectionConfig {
		FavoritesCollectionConfig(
			rows: folderRows,
			placeholderCount: folderState.placeholderCount,
			placeholderLabel: String(
				format: String(localized: "Loading %@"),
				String(localized: "Favorites")
			),
			isMutating: isMutating,
			previewGeneration: previewGeneration,
			coverPresentation: CoverPresentationStore.shared.presentation,
			onNeedPreview: { [viewModel, authManager, accountManager] folderID in
				viewModel.bind(authManager: authManager, accountManager: accountManager)
				viewModel.loadPreviewIfNeeded(for: folderID)
			},
			onRetryPreview: { [viewModel, authManager, accountManager] folderID in
				viewModel.bind(authManager: authManager, accountManager: accountManager)
				viewModel.retryPreview(for: folderID)
			},
			onNearEnd: { [viewModel, authManager, accountManager] in
				viewModel.bind(authManager: authManager, accountManager: accountManager)
				Task { await viewModel.loadMoreCollectedIfNeeded() }
			},
			onOpenFolder: { [coordinator] folder in
				coordinator.navigate(
					to: .favoriteDetail(folder.id, folder.title, isSeason: folder.isCollectedSeason)
				)
			},
			onSelectVideo: { [coordinator] target in
				coordinator.navigateToVideo(target)
			},
			onRequestEdit: onEdit,
			onRequestUnsubscribe: onUnsubscribe,
			onRequestDelete: onDelete
		)
	}

	func makeSearchConfig() -> MineLibrarySectionedFeedConfig {
		MineLibrarySectionedFeedConfig(
			sections: searchSections,
			placeholderCount: searchState.placeholderCount,
			placeholderLabel: String(
				format: String(localized: "Loading %@"),
				activeSearchKeyword ?? ""
			),
			footerState: searchState.footer,
			coverPresentation: CoverPresentationStore.shared.presentation,
			onNearEndAppear: { [viewModel, authManager, accountManager] in
				viewModel.bind(authManager: authManager, accountManager: accountManager)
				Task { await viewModel.loadMoreSearchIfNeeded() }
			},
			onFooterAction: { [viewModel, authManager, accountManager] in
				viewModel.bind(authManager: authManager, accountManager: accountManager)
				Task { await viewModel.retrySearch() }
			},
			onSelectItem: { [viewModel, coordinator] id in
				guard case .string(let key) = id,
					  let item = viewModel.searchResults.first(where: { $0.resourceKey == key }),
					  let target = favoriteRouteTarget(item) else { return }
				coordinator.navigateToVideo(target)
			},
			makeTrailingMenu: nil,
			makeContextMenu: nil,
			onSwipeDelete: nil
		)
	}

	private static func makeSearchSections(
		items: [FavoriteContentResult.FavoriteMedia]
	) -> [MineLibraryRowSection] {
		guard !items.isEmpty else { return [] }
		let cardItems = items.map { item in
			MineLibraryCardItem(
				id: .string(item.resourceKey),
				title: item.title,
				sources: VideoCoverSources(widescreen: item.cover ?? ""),
				duration: item.duration ?? 0,
				subtitle: item.upper?.name,
				footer: .stats(play: item.cntInfo?.play, danmaku: item.cntInfo?.danmaku),
				isSelectable: item.isPlayableVideo,
				isUnavailable: !item.isPlayableVideo,
				statusBadge: item.isPlayableVideo ? nil : String(localized: "Unavailable"),
				statusBadgeStyle: .warning
			)
		}
		return [MineLibraryRowSection(id: "favorites-search", title: nil, items: cardItems)]
	}
}

import UIKit

enum LibraryPageState: Equatable {
	case content(MineFeedFooterState)
	case skeletons(Int)
	case folders(FavoritesViewModel.FolderTab)
	case historyEmpty, watchLaterEmpty, folderEmpty
	case peopleEmpty(FollowingListViewModel.Mode)
	case privateList(FollowingListViewModel.Mode)
	case noResults(String)
	case failure(String)
	case loginRequired
	case loading, continueLoading

	var placeholderCount: Int {
		if case .skeletons(let count) = self { return count }
		return 0
	}

	var footer: MineFeedFooterState {
		if case .content(let footer) = self { return footer }
		return .none
	}

	static func people(
		mode: FollowingListViewModel.Mode, hasRows: Bool, initial: Bool, query: String,
		failure: FollowingListViewModel.LoadFailure?, footer: MineFeedFooterState
	) -> Self {
		if hasRows { return .content(footer) }
		if initial { return .skeletons(6) }
		switch failure {
		case .privacy: return .privateList(mode)
		case .other(let message): return .failure(message)
		case .cancelled: return .failure("")
		case nil: return query.isEmpty ? .peopleEmpty(mode) : .noResults(query)
		}
	}

	static func favorites(
		tab: FavoritesViewModel.FolderTab, isEmpty: Bool, initial: Bool, error: String?
	) -> Self {
		guard isEmpty else { return .content(.none) }
		if initial { return .skeletons(4) }
		if let error { return .failure(error) }
		return .folders(tab)
	}

	static func favoriteSearch(
		keyword: String, isEmpty: Bool, initial: Bool, loadingMore: Bool, error: String?
	) -> Self {
		guard isEmpty else {
			return loadingMore ? .content(.loading) : rows(loading: false, error: error)
		}
		if initial { return .skeletons(6) }
		if let error { return .failure(error) }
		return .noResults(keyword)
	}

	static func history(
		hasItems: Bool, hasVisibleItems: Bool, query: String,
		loaded: Bool, loading: Bool, hasMore: Bool, error: String?
	) -> Self {
		if hasVisibleItems { return rows(loading: loading, error: error) }
		if hasItems && !query.isEmpty { return .noResults(query) }
		if !loaded && (loading || error == nil) { return .skeletons(6) }
		if let error { return .failure(error) }
		if loading { return .loading }
		// A nonempty server page can contain no entries of the selected kind.
		return hasMore ? .continueLoading : .historyEmpty
	}

	static func favoriteDetail(
		hasRows: Bool, initial: Bool, loading: Bool, error: String?, keyword: String?, canContinue: Bool
	) -> Self {
		if hasRows { return rows(loading: loading, error: error) }
		if initial { return .skeletons(6) }
		if let error { return .failure(error) }
		if loading { return .loading }
		if canContinue { return .continueLoading }
		if let keyword { return .noResults(keyword) }
		return .folderEmpty
	}

	static func watchLater(
		hasItems: Bool, hasVisibleItems: Bool, query: String,
		loaded: Bool, busy: Bool, error: String?
	) -> Self {
		if hasVisibleItems { return rows(loading: busy, error: error) }
		if hasItems { return .noResults(query) }
		if busy || (!loaded && error == nil) { return .skeletons(6) }
		if let error { return .failure(error) }
		return .watchLaterEmpty
	}

	private static func rows(loading: Bool, error: String?) -> Self {
		if let error { return .content(.error(message: error, retryTitle: String(localized: "Retry"))) }
		return .content(loading ? .loading : .none)
	}

	@MainActor
	func configuration(
		traits: UITraitCollection, onAction: @escaping () -> Void
	) -> UIContentUnavailableConfiguration? {
		lazy var config = UIContentUnavailableConfiguration.empty()
		switch self {
		case .content, .skeletons:
			return nil
		case .folders(.created):
			config.image = UIImage(systemName: "star.slash")
			config.text = String(localized: "No Favorites")
		case .folders(.collected):
			config.image = UIImage(systemName: "folder.badge.plus")
			config.text = String(localized: "No Subscribed Folders")
			config.secondaryText = String(localized: "Favorite folders you subscribe to will appear here.")
		case .folderEmpty:
			config.image = UIImage(systemName: "folder")
			config.text = String(localized: "Empty Folder")
		case .peopleEmpty(let mode):
			config.image = UIImage(systemName: "person.2")
			config.text = mode == .following ? String(localized: "No People You Follow") : mode.title
		case .privateList(let mode):
			config.image = UIImage(systemName: "lock")
			config.text = String(localized: "Hidden")
			config.secondaryText = mode.privacyMessage
		case .historyEmpty:
			config.image = UIImage(systemName: "clock.arrow.circlepath")
			config.text = String(localized: "No Watch History")
		case .watchLaterEmpty:
			config.image = UIImage(systemName: "clock")
			config.text = String(localized: "Watch Later is Empty")
			config.secondaryText = String(localized: "Videos you save to Watch Later will appear here.")
		case .noResults(let query):
			var state = UIContentUnavailableConfigurationState(traitCollection: traits)
			state.searchText = query
			config = UIContentUnavailableConfiguration.search().updated(for: state)
		case .failure(let message):
			config.image = UIImage(systemName: "exclamationmark.triangle")
			config.text = String(localized: "Load Failed")
			config.secondaryText = message
		case .loginRequired:
			config.image = UIImage(systemName: "person.crop.circle")
			config.text = String(localized: "Login required")
			config.button = .filled()
			config.button.title = String(localized: "Log In")
			config.buttonProperties.primaryAction = UIAction { _ in onAction() }
		case .loading:
			config = .loading()
		case .continueLoading:
			config.button = .bordered()
			config.button.buttonSize = .large
			config.button.title = String(localized: "Continue Loading")
			config.buttonProperties.primaryAction = UIAction { _ in onAction() }
		}
		switch self {
		case .failure, .privateList:
			config.button = .filled()
			config.button.title = String(localized: "Retry")
			config.buttonProperties.primaryAction = UIAction { _ in onAction() }
		default: break
		}
		config.background = .clear()
		config.textProperties.numberOfLines = 0
		config.secondaryTextProperties.numberOfLines = 0
		return config
	}
}

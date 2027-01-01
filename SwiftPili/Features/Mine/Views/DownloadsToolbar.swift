import UIKit

enum DownloadsToolbarAction: Equatable {
	case play, select, toggleAll, done, pauseAll, resumeAll, sort(DownloadSortOption), clean, manageStorage
}

@MainActor
final class DownloadsToolbar: NSObject, UISearchBarDelegate {
	struct State: Equatable {
		let selecting: Bool
		let canSelect: Bool
		let allSelected: Bool
		let canPlay: Bool
		let sort: DownloadSortOption?
		let hasMissing: Bool
		let canPause: Bool
		let canResume: Bool
		var canManageStorage: Bool = false
		var storageSubtitle: String? = nil
	}

	private weak var owner: UIViewController?
	private let navigationSearch: LibraryNavigationSearch
	private var search: UISearchController { navigationSearch.controller }
	private let play = UIBarButtonItem()
	private let select = UIBarButtonItem()
	private let more = UIBarButtonItem()
	private let toggle = UIBarButtonItem()
	private let done = UIBarButtonItem()
	private var state: State?
	var onAction: ((DownloadsToolbarAction) -> Void)?
	var onSearch: ((String) -> Void)?

	init(navigationSearch: LibraryNavigationSearch = LibraryNavigationSearch()) {
		self.navigationSearch = navigationSearch
		super.init()
		search.obscuresBackgroundDuringPresentation = false
		search.hidesNavigationBarDuringPresentation = false
		search.searchBar.placeholder = String(localized: "Search downloads")
		search.searchBar.delegate = self
		play.primaryAction = UIAction(image: UIImage(systemName: "play.fill")) { [weak self] _ in self?.onAction?(.play) }
		play.accessibilityLabel = String(localized: "Play All")
		play.accessibilityIdentifier = "downloads.playAll"
		select.primaryAction = UIAction(title: String(localized: "Select")) { [weak self] _ in self?.onAction?(.select) }
		select.accessibilityIdentifier = "downloads.select"
		more.image = UIImage(systemName: NavigationButtonStyle.more)
		more.accessibilityLabel = String(localized: "Download actions")
		more.accessibilityIdentifier = "downloads.more"
		done.primaryAction = UIAction(title: String(localized: "Done")) { [weak self] _ in self?.onAction?(.done) }
		done.style = .done
		done.accessibilityIdentifier = "downloads.doneSelecting"
		toggle.accessibilityIdentifier = "downloads.selectAll"
	}

	func configure(_ next: State, query: String) {
		if search.searchBar.text != query, !search.searchBar.isFirstResponder { search.searchBar.text = query }
		guard next != state else { return }
		state = next
		play.isEnabled = next.canPlay
		select.isEnabled = next.canSelect
		let title = next.allSelected ? String(localized: "Deselect All") : String(localized: "Select All")
		toggle.primaryAction = UIAction(title: title) { [weak self] _ in self?.onAction?(.toggleAll) }
		var items: [UIMenuElement] = []
		if next.canPause {
			items.append(UIAction(title: String(localized: "Pause All"), image: UIImage(systemName: "pause.fill")) { [weak self] _ in
				self?.onAction?(.pauseAll)
			})
		}
		if next.canResume {
			items.append(UIAction(title: String(localized: "Resume All"), image: UIImage(systemName: "play.fill")) { [weak self] _ in
				self?.onAction?(.resumeAll)
			})
		}
		if let sort = next.sort {
			let options = DownloadSortOption.allCases.map { option in
				UIAction(title: option.label, state: option == sort ? .on : .off) { [weak self] _ in
					self?.onAction?(.sort(option))
				}
			}
			items.append(UIMenu(title: String(localized: "Sort"), image: UIImage(systemName: "arrow.up.arrow.down"),
								options: .singleSelection, children: options))
			if next.canManageStorage {
				let cleanup = UIAction(title: String(localized: "Storage Cleanup"), image: UIImage(systemName: "internaldrive")) { [weak self] _ in
					self?.onAction?(.manageStorage)
				}
				cleanup.subtitle = next.storageSubtitle
				items.append(cleanup)
			}
			if next.hasMissing {
				items.append(UIAction(title: String(localized: "Clean Missing"), image: UIImage(systemName: "trash"),
									  attributes: .destructive) { [weak self] _ in self?.onAction?(.clean) })
			}
		}
		more.menu = UIMenu(children: items)
		more.isEnabled = !items.isEmpty
	}

	func updateStorageSubtitle(_ subtitle: String, query: String) {
		guard var next = state, next.canManageStorage, next.storageSubtitle != subtitle else { return }
		next.storageSubtitle = subtitle
		configure(next, query: query)
	}

	func install(on candidate: UIViewController?) {
		guard let candidate else { return }
		if owner !== candidate { remove() }
		owner = candidate
		// Search belongs to the page, not to the loaded list, so it is there before any data arrives.
		navigationSearch.install(on: candidate)
		guard let state else { return }
		let item = candidate.navigationItem
		let buttons: [UIBarButtonItem]
		if state.selecting {
			buttons = state.canSelect ? [done, toggle] : [done]
		} else if !state.canSelect && !state.canPlay {
			// Leave the title room on compact phones. Active downloads may
			// still provide pause and resume actions in the menu.
			buttons = more.isEnabled ? [more] : []
		} else {
			buttons = [more, select, play]
		}
		if item.rightBarButtonItems != buttons { item.rightBarButtonItems = buttons }
	}

	func remove() {
		navigationSearch.remove()
		guard let item = owner?.navigationItem else { return }
		item.rightBarButtonItems?.removeAll { [play, select, more, toggle, done].contains($0) }
		owner = nil
	}

	func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) { onSearch?(searchText) }
	func searchBarCancelButtonClicked(_ searchBar: UISearchBar) { onSearch?("") }
}

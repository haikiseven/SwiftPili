import UIKit

@MainActor
final class BangumiEpisodePageController: UIViewController, UISearchResultsUpdating {
	enum Result {
		case close
		case select(PGCSeasonInfo.Episode)
		case download
	}

	private let episodes = VideoEpisodeCollectionViewController()
	private let sections = PillBarView<String>()
	private lazy var sectionHeight = sections.heightAnchor.constraint(equalToConstant: 0)
	private let empty = UIContentUnavailableView(configuration: UIContentUnavailableConfiguration.search())
	private let search = UISearchController(searchResultsController: nil)
	private let toggle = UIBarButtonItem()
	private lazy var download = UIBarButtonItem(image: UIImage(systemName: "arrow.down.circle"), style: .plain,
											   target: self, action: #selector(requestDownload))
	private var state: BangumiEpisodePageState?
	private var mode: VideoEpisodeDrawerDisplayMode = .list
	private var canDownload = false
	private var onMode: ((VideoEpisodeDrawerDisplayMode) -> Void)?
	private var onFinish: ((Result) -> Void)?
	private var finished = false

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = UINavigationController.readingSheetBackgroundColor
		definesPresentationContext = true
		navigationItem.largeTitleDisplayMode = .never
		toggle.accessibilityIdentifier = "bangumi.episodes.displayMode"
		toggle.target = self
		toggle.action = #selector(toggleMode)
		download.accessibilityLabel = String(localized: "Download")
		download.accessibilityIdentifier = "bangumi.episodes.batchDownload"
		navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
			self?.finish(.close)
		})
		search.obscuresBackgroundDuringPresentation = false
		search.hidesNavigationBarDuringPresentation = false
		search.searchBar.placeholder = String(localized: "Search episodes")
		navigationItem.preferredSearchBarPlacement = .stacked
		navigationItem.hidesSearchBarWhenScrolling = true

		addChild(episodes)
		empty.isUserInteractionEnabled = false
		empty.isHidden = true
		let safe = view.safeAreaLayoutGuide
		let content: [UIView] = [sections, episodes.view, empty]
		for child in content {
			child.translatesAutoresizingMaskIntoConstraints = false
			view.addSubview(child)
			NSLayoutConstraint.activate([
				child.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
				child.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
			])
		}
		view.keyboardLayoutGuide.usesBottomSafeArea = false
		NSLayoutConstraint.activate([
			sections.topAnchor.constraint(equalTo: safe.topAnchor), sectionHeight,
			episodes.view.topAnchor.constraint(equalTo: sections.bottomAnchor),
			episodes.view.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
			empty.topAnchor.constraint(equalTo: episodes.view.topAnchor),
			empty.bottomAnchor.constraint(equalTo: episodes.view.bottomAnchor),
		])
		episodes.didMove(toParent: self)
		setContentScrollView(episodes.contentScrollView(for: .top), for: .top)
		registerForTraitChanges([UITraitHorizontalSizeClass.self, UITraitPreferredContentSizeCategory.self,
								 UITraitUserInterfaceStyle.self]) { (page: BangumiEpisodePageController, _) in
			page.render()
		}
		render()
	}

	func update(state: BangumiEpisodePageState, mode: VideoEpisodeDrawerDisplayMode, canDownload: Bool,
				onMode: @escaping (VideoEpisodeDrawerDisplayMode) -> Void, onFinish: @escaping (Result) -> Void) {
		guard !finished else { return }
		var next = state
		if let previous = self.state, next.sections.contains(where: { $0.id == previous.section.id }) {
			next.selectSection(previous.section.id)
			next.search(previous.query)
		}
		self.state = next
		self.mode = mode
		self.canDownload = canDownload
		self.onMode = onMode
		self.onFinish = onFinish
		render()
	}

	@objc func requestDownload() {
		guard canDownload else { return }
		finish(.download)
	}

	@objc func toggleMode() {
		guard !finished, state != nil else { return }
		mode = mode.next
		render()
		onMode?(mode)
	}

	func selectSection(_ id: String) {
		guard !finished, state?.section.id != id else { return }
		state?.selectSection(id)
		render()
	}

	func updateSearchResults(for searchController: UISearchController) {
		guard !finished, searchController === search, state?.canSearch == true,
			  search.searchBar.searchTextField.markedTextRange == nil else { return }
		let text = search.searchBar.text ?? ""
		guard text != state?.query else { return }
		state?.search(text)
		renderList()
	}

	private func render() {
		guard !finished, isViewLoaded, let state else { return }
		title = state.section.title
		toggle.image = UIImage(systemName: mode.toggleIconName)
		toggle.accessibilityLabel = mode == .list ? String(localized: "Grid View") : String(localized: "List View")
		navigationItem.rightBarButtonItems = canDownload ? [toggle, download] : [toggle]
		if state.canSearch {
			if search.searchBar.text != state.query, search.searchBar.searchTextField.markedTextRange == nil {
				search.searchBar.text = state.query
			}
			search.searchResultsUpdater = self
			if navigationItem.searchController !== search { navigationItem.searchController = search }
		} else if navigationItem.searchController != nil {
			search.searchResultsUpdater = nil
			search.isActive = false
			search.searchBar.text = ""
			navigationItem.searchController = nil
		}

		let showSections = state.sections.count > 1
		sections.isHidden = !showSections
		if showSections {
			sections.configure(entries: state.sections.map {
				.init(id: $0.id, title: "\($0.title) (\($0.episodes.count))")
			}, selection: state.section.id, style: .filterChip, horizontalInset: AppSpacing.l,
			   verticalInset: 6) { [weak self] id in self?.selectSection(id) }
		}
		sectionHeight.constant = showSections ? sections.intrinsicBarHeight(for: .filterChip, verticalInset: 6) : 0
		renderList()
	}

	private func renderList() {
		guard let state else { return }
		let snapshot = state.snapshot(mode: mode, regular: traitCollection.horizontalSizeClass == .regular)
		empty.isHidden = !snapshot.rows.isEmpty
		if snapshot.rows.isEmpty {
			var configuration = UIContentUnavailableConfigurationState(traitCollection: traitCollection)
			configuration.searchText = state.query
			empty.configuration = UIContentUnavailableConfiguration.search().updated(for: configuration)
		}
		episodes.update(items: snapshot.rows.map(\.item), displayMode: mode, gridColumnCount: snapshot.columns,
						scrollToActiveID: snapshot.activeID, scrollContextKey: snapshot.contextKey,
						desiredBottomSafeAreaInset: 0) { [weak self] index in
			guard snapshot.rows.indices.contains(index) else { return }
			let row = snapshot.rows[index]
			self?.finish(row.item.isCurrent ? .close : .select(row.episode))
		}
	}

	private func finish(_ result: Result) {
		guard !finished else { return }
		let callback = onFinish
		tearDown()
		callback?(result)
	}

	func tearDown() {
		finished = true
		onMode = nil
		onFinish = nil
		search.searchResultsUpdater = nil
		if search.isActive { search.isActive = false }
	}
}

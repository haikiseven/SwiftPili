import UIKit

@MainActor
final class PortraitDetailsPageController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate {
	typealias State = PortraitDetailsPageState
	private var state: State?
	private var send: ((State.Action) -> Void)?
	private var accent = UIColor.biliAccent
	private var width: CGFloat = 0
	private let loading = UIActivityIndicatorView(style: .medium)
	private let toast = NativeToastView(effect: nil)
	private var message: ToastMessage?
	private lazy var list = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())

	override func viewDidLoad() {
		super.viewDidLoad()
		title = String(localized: "Details & Episodes")
		navigationItem.largeTitleDisplayMode = .never
		var standard = UIButton.Configuration.plain()
		standard.title = String(localized: "Standard View")
		standard.image = UIImage(systemName: "rectangle.topthird.inset.filled",
								 withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1))
		standard.imagePadding = 4
		standard.contentInsets = .zero
		standard.titleTextAttributesTransformer = .init { incoming in
			var result = incoming
			result.font = .preferredFont(forTextStyle: .subheadline)
			return result
		}
		let button = UIButton(configuration: standard)
		button.addAction(UIAction { [weak self] _ in self?.send?(.standardView) }, for: .touchUpInside)
		button.accessibilityIdentifier = "portrait.details.standardView"
		navigationItem.rightBarButtonItem = UIBarButtonItem(customView: button)
		navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
			self?.send?(.done)
		})

		view.backgroundColor = UINavigationController.readingSheetBackgroundColor
		list.backgroundColor = .clear
		setContentScrollView(list, for: .top)
		list.alwaysBounceVertical = true
		list.registerUnavailableCell()
		list.dataSource = self
		list.delegate = self
		list.contentInset = .init(top: 14, left: 0, bottom: 36, right: 0)
		let cells: [UICollectionViewCell.Type] = [PortraitDetailsPageCell.self, PortraitDetailsPageDescriptionCell.self,
			UIKitVideoJointCreatorsCell.self, UIKitVideoDescriptionCell.self,
			VideoEpisodeCardCell.self, UIKitGridVideoCell.self]
		for type in cells { list.register(type, forCellWithReuseIdentifier: String(describing: type)) }
		toast.alpha = 0
		for subview in [list, loading, toast] as [UIView] {
			subview.translatesAutoresizingMaskIntoConstraints = false
			view.addSubview(subview)
		}
		NSLayoutConstraint.activate([
			list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			list.topAnchor.constraint(equalTo: view.topAnchor),
			list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
			loading.centerXAnchor.constraint(equalTo: view.centerXAnchor),
			loading.centerYAnchor.constraint(equalTo: view.centerYAnchor),
			toast.centerXAnchor.constraint(equalTo: view.centerXAnchor),
			toast.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -32),
			toast.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
		])
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitHorizontalSizeClass.self]) {
			(page: PortraitDetailsPageController, _) in page.list.reloadData()
		}
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		guard abs(width - list.bounds.width) > 0.5 else { return }
		width = list.bounds.width
		list.collectionViewLayout.invalidateLayout()
		if let state {
			for path in list.indexPathsForVisibleItems where path.section == state.rows.count && state.videos.indices.contains(path.item) {
				if let cell = list.cellForItem(at: path) as? UIKitGridVideoCell {
					configure(cell, video: state.videos[path.item], cover: state.cover)
				}
			}
		}
	}

	func update(state next: State?, toast: ToastMessage?, accent: UIColor, animated: Bool,
				send: @escaping (State.Action) -> Void) {
		loadViewIfNeeded()
		self.send = send
		show(toast?.style == .error ? nil : toast, animated: animated)
		if next == nil { loading.startAnimating() } else { loading.stopAnimating() }
		let previous = state
		let sameAccent = self.accent.isEqual(accent)
		self.accent = accent
		guard let next, let previous, previous.info.aid == next.info.aid, previous.cover == next.cover, sameAccent else {
			state = next
			list.reloadData()
			return
		}
		let sameVideos = UIKitVideoRelatedState.content(previous.videos) == .content(next.videos)
			&& previous.videos.elementsEqual(next.videos, by: { $0.owner.name == $1.owner.name && $0.cover43 == $1.cover43 })
		if previous.rows == next.rows, sameVideos {
			state = next
		} else if list.window != nil, previous.rows.contains(.description) == next.rows.contains(.description) {
			// Late rows and related videos only touch their own sections; a full reload would drop every
			// measured height. The tags inset depends on a preceding description, so that change reloads.
			applySections(from: previous, to: next, reloadsVideos: !sameVideos)
		} else {
			state = next
			list.reloadData()
			return
		}
		let changes = next.rows.indices.filter {
			previous.rows.contains(next.rows[$0]) && next.changed(next.rows[$0], from: previous)
		}
		if !changes.isEmpty { list.reconfigureItems(at: changes.map { IndexPath(item: 0, section: $0) }) }
	}

	private func applySections(from previous: State, to next: State, reloadsVideos: Bool) {
		let list = self.list
		var deleted = IndexSet(previous.rows.indices.filter { !next.rows.contains(previous.rows[$0]) })
		var inserted = IndexSet(next.rows.indices.filter { !previous.rows.contains(next.rows[$0]) })
		let hadVideos = !previous.videos.isEmpty
		let hasVideos = !next.videos.isEmpty
		// A reload keeps its old index, which is ambiguous once rows shift; replace the grid instead.
		if hadVideos, !hasVideos || reloadsVideos { deleted.insert(previous.rows.count) }
		if hasVideos, !hadVideos || reloadsVideos { inserted.insert(next.rows.count) }
		// Sections can arrive above a scrolled viewport; keep its first surviving item where it is.
		var anchor: (path: IndexPath, viewportY: CGFloat)?
		let edge = list.contentOffset.y + list.adjustedContentInset.top
		if edge > 0.5 {
			for old in list.indexPathsForVisibleItems.sorted() {
				guard let frame = list.layoutAttributesForItem(at: old)?.frame, frame.maxY > edge else { continue }
				let section: Int? = old.section < previous.rows.count
					? next.rows.firstIndex(of: previous.rows[old.section])
					: (next.videos.indices.contains(old.item) ? next.rows.count : nil)
				guard let section else { continue }
				anchor = (IndexPath(item: old.item, section: section), frame.minY - list.contentOffset.y)
				break
			}
		}
		UIView.performWithoutAnimation {
			list.performBatchUpdates({
				// The collection view snapshots the old counts before running this block.
				self.state = next
				if !deleted.isEmpty { list.deleteSections(deleted) }
				if !inserted.isEmpty { list.insertSections(inserted) }
			}, completion: nil)
			guard let anchor else { return }
			// UIKit can already adjust the content offset while resolving estimated
			// heights. Preserve screen position directly, including after cells that
			// entered the viewport during the first correction have measured.
			for _ in 0..<2 {
				list.layoutIfNeeded()
				guard let y = list.layoutAttributesForItem(at: anchor.path)?.frame.minY else { break }
				let minY = -list.adjustedContentInset.top
				let maxY = max(minY, list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height)
				let target = min(maxY, max(minY, y - anchor.viewportY))
				guard abs(list.contentOffset.y - target) > 0.5 else { break }
				list.contentOffset.y = target
			}
		}
	}

	func tearDown() {
		send = nil
		state = nil
		list.delegate = nil
		list.dataSource = nil
		loading.stopAnimating()
		toast.configure(nil)
	}

	private func show(_ next: ToastMessage?, animated: Bool) {
		guard next != message else { return }
		message = next
		toast.configure(next)
		UIView.animate(withDuration: animated ? 0.3 : 0, delay: 0, options: [.beginFromCurrentState]) {
			self.toast.alpha = next == nil ? 0 : 1
		}
	}

	private func makeLayout() -> UICollectionViewLayout {
		UICollectionViewCompositionalLayout { [weak self] index, environment in
			guard let state = self?.state else { return nil }
			if state.rows.indices.contains(index) {
				let row = state.rows[index]
				let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(88))
				let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [.init(layoutSize: size)])
				let section = NSCollectionLayoutSection(group: group)
				let followsDescription = row == .tags && index > 0 && state.rows[index - 1] == .description
				section.contentInsets = .init(top: index == 0 ? 0 : (followsDescription ? 12 : 18), leading: 0,
											  bottom: 0, trailing: 0)
				return section
			}
			let cover = state.cover
			let width = environment.container.effectiveContentSize.width
			let traits = environment.traitCollection
			let title = UIKitFeedFont.font(for: .cardTitle, weight: .semibold, traitCollection: traits)
			let meta = UIKitFeedFont.font(for: .cardMeta, traitCollection: traits)
			let height = cover.height(forWidth: max(1, State.columnWidth(width))) + ceil(title.lineHeight * 2) + ceil(meta.lineHeight) + 15
			let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(ceil(height)))
			let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .fractionalHeight(1)))
			let group = NSCollectionLayoutGroup.horizontal(layoutSize: size, repeatingSubitem: item, count: State.columns(width: width))
			group.interItemSpacing = .fixed(12)
			let section = NSCollectionLayoutSection(group: group)
			section.interGroupSpacing = 12
			section.contentInsets = .init(top: 12, leading: 16, bottom: 0, trailing: 16)
			return section
		}
	}

	func numberOfSections(in collectionView: UICollectionView) -> Int {
		guard let state else { return 0 }
		return state.rows.count + (state.videos.isEmpty ? 0 : 1)
	}

	func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
		guard let state else { return 0 }
		return section == state.rows.count ? state.videos.count : 1
	}

	func collectionView(_ collectionView: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
		guard let state, (state.rows.indices.contains(path.section) && path.item == 0)
				|| (path.section == state.rows.count && state.videos.indices.contains(path.item)) else {
			return collectionView.dequeueUnavailableCell(at: path)
		}
		func dequeue<Cell: UICollectionViewCell>(_ type: Cell.Type) -> Cell {
			let id = String(describing: type)
			guard let cell = collectionView.dequeueReusableCell(withReuseIdentifier: id, for: path) as? Cell else {
				preconditionFailure("Incorrect registration for \(id)")
			}
			return cell
		}
		if path.section == state.rows.count {
			let cell = dequeue(UIKitGridVideoCell.self)
			configure(cell, video: state.videos[path.item], cover: state.cover)
			return cell
		}
		let action: (State.Action) -> Void = { [weak self] in self?.send?($0) }
		let row = state.rows[path.section]
		switch row {
		case .title, .creator, .related:
			let cell = dequeue(PortraitDetailsPageCell.self)
			cell.send = action
			if row == .title { cell.configureTitle(state, accent: accent) }
			else if row == .creator { cell.configureCreator(state, accent: accent) }
			else { cell.configureRelated(count: state.videos.count) }
			return cell
		case .staff:
			let cell = dequeue(UIKitVideoJointCreatorsCell.self)
			cell.configure(staff: state.info.staff ?? [], horizontalInset: 16) { mid in
				if mid > 0 { action(.user(mid)) }
			}
			return cell
		case .parts, .season:
			let cell = dequeue(VideoEpisodeCardCell.self)
			if let bar = row == .parts ? state.parts : state.season {
				cell.configure(model: bar) { action(row == .parts ? .parts : .season) }
			}
			return cell
		case .description:
			let cell = dequeue(PortraitDetailsPageDescriptionCell.self)
			cell.send = action
			cell.configure(desc: state.info.desc, links: state.info.descLinks, accent: accent)
			return cell
		case .tags:
			let cell = dequeue(UIKitVideoDescriptionCell.self)
			let tags = state.tags
			cell.configure(desc: "", descLinks: [:], musicTags: tags.music, normalTags: tags.normal,
						   horizontalInset: 16, onToggleCollapse: {}, onOpenURL: { action(.url($0)) },
						   onSelectMusic: { if let selection = tags.action(for: $0) { action(selection) } },
						   onSelectTag: { if let selection = tags.action(for: $0) { action(selection) } })
			return cell
		}
	}

	private func configure(_ cell: UIKitGridVideoCell, video: VideoCard, cover: CoverPresentation) {
		cell.configure(.init(title: video.title, sources: VideoCoverSources(widescreen: video.pic, fourByThree: video.mobileCoverURL),
							 duration: video.duration, ownerName: video.owner.name, viewCount: video.stat.view,
							 columnWidth: State.columnWidth(list.bounds.width), coverPresentation: cover))
	}

	private func video(at path: IndexPath) -> VideoCard? {
		guard let state, path.section == state.rows.count, state.videos.indices.contains(path.item) else { return nil }
		return state.videos[path.item]
	}

	func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
		video(at: indexPath) != nil
	}

	func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
		guard let video = video(at: indexPath) else { return }
		collectionView.deselectItem(at: indexPath, animated: false)
		send?(.related(video))
	}

	func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
						point: CGPoint) -> UIContextMenuConfiguration? {
		guard let path = indexPaths.first, let video = video(at: path) else { return nil }
		return VideoDetailCollectionViewController.contextMenuConfiguration(for: video)
	}

	func collectionView(_ collectionView: UICollectionView, contextMenuConfiguration configuration: UIContextMenuConfiguration,
						highlightPreviewForItemAt path: IndexPath) -> UITargetedPreview? {
		VideoDetailCollectionViewController.makeGridContextMenuPreview(in: collectionView, at: path)
	}

	func collectionView(_ collectionView: UICollectionView, contextMenuConfiguration configuration: UIContextMenuConfiguration,
						dismissalPreviewForItemAt path: IndexPath) -> UITargetedPreview? {
		VideoDetailCollectionViewController.makeGridContextMenuPreview(in: collectionView, at: path)
	}
}

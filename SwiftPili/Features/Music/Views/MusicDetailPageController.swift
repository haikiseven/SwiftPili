import UIKit

@MainActor
final class MusicDetailPageController: UIKitBaseCollectionViewController, UICollectionViewDataSource {
	enum Action {
		case route(Route), video(VideoRouteTarget), copy(String), retry
	}

	private var destination: MusicDestination
	private let model: MusicDetailViewModel
	private let navigate: (Route) -> Void
	private let play: (VideoRouteTarget) -> Bool
	private var onNavigateAway: (() -> Void)?
	private var dismissSheet: (() -> Void)?
	private var covers = CoverPresentationStore.shared.presentation
	private let more = UIBarButtonItem(image: UIImage(systemName: NavigationButtonStyle.more), menu: UIMenu(children: []))
	private lazy var closeItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
		guard let self, active else { return }
		dismissSheet?()
	})
	private var feedbackTask: Task<Void, Never>?
	// What the collection view was last given, so a model change only touches what differs.
	private var shownHeader: MusicDetailHeaderCell.Content?
	private var shownVideos: [MusicRecommendVideo] = []
	private var closed = false
	private var disappearing = false
	private var active: Bool { !closed && !disappearing && model.isCurrent }

	convenience init(destination: MusicDestination, coordinator: AppCoordinator) {
		self.init(destination: destination, model: MusicDetailViewModel(reference: destination.reference),
				  navigate: { coordinator.navigate(to: $0) }, play: { coordinator.navigateToVideo($0) })
	}

	init(destination: MusicDestination, model: MusicDetailViewModel,
		 navigate: @escaping (Route) -> Void, play: @escaping (VideoRouteTarget) -> Bool) {
		self.destination = destination
		self.model = model
		self.navigate = navigate
		self.play = play
		super.init(nibName: nil, bundle: nil)
		title = String(localized: "Music")
		navigationItem.largeTitleDisplayMode = .never
		more.accessibilityLabel = NavigationButtonStyle.moreLabel
		more.menu = moreMenu()
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		syncSheetSurface()
		view.tintColor = .biliAccent
		setContentScrollView(collectionView, for: .top)
		collectionView.register(MusicDetailHeaderCell.self, forCellWithReuseIdentifier: "header")
		collectionView.register(MusicVideoRowCell.self, forCellWithReuseIdentifier: "video")
		collectionView.dataSource = self
		model.onChange = { [weak self] in self?.modelDidChange() }
		registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (page: MusicDetailPageController, _) in
			page.collectionView.reloadData()
		}
	}

	func update(destination: MusicDestination, covers: CoverPresentation,
				onNavigateAway: (() -> Void)?, dismiss: (() -> Void)? = nil) {
		guard !closed, model.isCurrent, model.reference == destination.reference else { return }
		let changed = self.destination != destination
		let menuChanged = changed || (self.onNavigateAway == nil) != (onNavigateAway == nil)
		self.destination = destination
		self.onNavigateAway = onNavigateAway
		let sheetChanged = (dismissSheet != nil) != (dismiss != nil)
		dismissSheet = dismiss
		syncSheetSurface()
		if menuChanged { more.menu = moreMenu() }
		if changed || sheetChanged || self.covers != covers {
			self.covers = covers
			if isViewLoaded { collectionView.reloadData() }
		}
		installNavigation()
	}

	private func syncSheetSurface() {
		guard isViewLoaded else { return }
		view.backgroundColor = dismissSheet != nil
			? UINavigationController.readingSheetBackgroundColor
			: .systemBackground
	}

	private func installNavigation() {
		guard active else { return }
		if dismissSheet != nil {
			if navigationItem.leftBarButtonItem !== closeItem { navigationItem.leftBarButtonItem = closeItem }
		} else {
			removeCloseButton()
		}
		if navigationItem.rightBarButtonItem !== more { navigationItem.rightBarButtonItem = more }
	}

	private func removeMoreButton() {
		if navigationItem.rightBarButtonItem === more { navigationItem.rightBarButtonItem = nil }
	}

	private func removeCloseButton() {
		if navigationItem.leftBarButtonItem === closeItem { navigationItem.leftBarButtonItem = nil }
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		disappearing = false
		guard active else { return }
		installNavigation()
		model.load()
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		installNavigation()
	}

	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
		disappearing = true
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		stopTasks()
	}

	private func stopTasks() {
		model.cancel()
		feedbackTask?.cancel()
		feedbackTask = nil
		header?.setCopied(false)
	}

	override func tearDown() {
		guard !closed else { return }
		closed = true
		model.onChange = nil
		stopTasks()
		removeMoreButton()
		removeCloseButton()
		onNavigateAway = nil
		dismissSheet = nil
		collectionView.dataSource = nil
		collectionView.delegate = nil
		super.tearDown()
	}

	func perform(_ action: Action) {
		guard active else { return }
		switch action {
		case .route(let route):
			onNavigateAway?()
			navigate(route)
		case .video(let target):
			if play(target) { onNavigateAway?() }
		case .retry:
			model.load()
		case .copy(let value):
			let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
			guard !text.isEmpty else { return }
			UIPasteboard.general.string = text
			UINotificationFeedbackGenerator().notificationOccurred(.success)
			header?.setCopied(true)
			feedbackTask?.cancel()
			feedbackTask = Task { [weak self] in
				try? await Task.sleep(for: .seconds(1.6))
				guard !Task.isCancelled else { return }
				self?.feedbackTask = nil
				self?.header?.setCopied(false)
			}
		}
	}

	private func moreMenu() -> UIMenu {
		let url = destination.officialURL
		let share = UIAction(title: ContentActionKind.share.title, image: UIImage(systemName: ContentActionKind.share.symbol())) {
			[weak self] _ in
			guard let self, active, destination.officialURL == url, viewIfLoaded?.window != nil else { return }
			let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
			activity.popoverPresentationController?.barButtonItem = more
			present(activity, animated: true)
		}
		let copy = UIAction(title: String(localized: "Copy Music Link"), image: UIImage(systemName: "link")) {
			[weak self] _ in
			guard self?.destination.officialURL == url else { return }
			self?.perform(.copy(url.absoluteString))
		}
		var actions: [UIMenuElement] = [UIMenu(options: .displayInline, children: [share, copy])]
		if onNavigateAway == nil, let id = destination.originVideoID {
			actions.append(UIAction(title: String(localized: "Open Source Video"), image: UIImage(systemName: "play.circle")) {
				[weak self] _ in
				guard self?.onNavigateAway == nil else { return }
				self?.perform(.video(VideoRouteTarget(videoID: id)))
			})
		}
		actions.append(UIAction(title: String(localized: "Open Official Page"), image: UIImage(systemName: "globe")) {
			[weak self] _ in
			guard self?.destination.officialURL == url else { return }
			self?.perform(.route(.inAppWeb(url)))
		})
		return UIMenu(children: actions)
	}

	// MARK: - Self-sizing header and reusable video rows

	private var header: MusicDetailHeaderCell? {
		collectionView.cellForItem(at: IndexPath(item: 0, section: 0)) as? MusicDetailHeaderCell
	}

	override var layoutHorizontalInset: CGFloat { AppSpacing.inset }
	override var allowsSelectionHighlight: Bool { false }

	private var heroGap: CGFloat?

	static func heroGap(safe: CGRect, division: CGRect?) -> CGFloat? {
		guard let division, DetailSplitPolicy.panes(in: safe, division: division, rtl: false) != nil else { return nil }
		let gap = 2 * abs(division.midX - safe.midX) + division.width + 2 * AppSpacing.m
		return gap <= 620 - 2 * 192 ? gap : nil
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		let gap = Self.heroGap(safe: view.safeAreaLayoutGuide.layoutFrame, division: view.activeVerticalDivision)
		guard gap != heroGap else { return }
		heroGap = gap
		collectionView.reloadData()
	}

	override func makeCollectionLayout() -> UICollectionViewLayout {
		UICollectionViewCompositionalLayout { _, environment in
			let width = environment.container.effectiveContentSize.width
			let inset = max(AppSpacing.inset, (width - 620) / 2)
			let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(72))
			let item = NSCollectionLayoutItem(layoutSize: size)
			let section = NSCollectionLayoutSection(group: .vertical(layoutSize: size, subitems: [item]))
			section.contentInsets = .init(top: 12, leading: inset, bottom: 28, trailing: inset)
			section.interGroupSpacing = 8
			return section
		}
	}

	private func modelDidChange() {
		let content = MusicDetailHeaderCell.Content(destination: destination, model: model, heroGap: heroGap, isSheet: dismissSheet != nil)
		let old = shownVideos, videos = model.recommendedVideos
		let headerChanged = content != shownHeader
		guard headerChanged || videos != old else { return }
		// A full reload recycles the header and drops its loaded artwork, so keep it for the cases
		// the collection view cannot update in place.
		let list = collectionView
		guard list.window != nil, videos.starts(with: old), list.numberOfItems(inSection: 0) == 1 + old.count else {
			list.reloadData()
			return
		}
		UIView.performWithoutAnimation {
			list.performBatchUpdates {
				if headerChanged { list.reconfigureItems(at: [IndexPath(item: 0, section: 0)]) }
				list.insertItems(at: (old.count ..< videos.count).map { IndexPath(item: $0 + 1, section: 0) })
			}
		}
	}

	override func contentWidthDidChange(from oldWidth: CGFloat, to newWidth: CGFloat) {
		if min(620, oldWidth) != min(620, newWidth) { collectionView.reloadData() }
	}

	override func traitsDidChange() { collectionView.reloadData() }

	func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
		shownVideos = model.recommendedVideos
		return 1 + shownVideos.count
	}

	func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
		let isHeader = indexPath.item == 0
		let cell = collectionView.dequeueReusableCell(withReuseIdentifier: isHeader ? "header" : "video", for: indexPath)
		if let header = cell as? MusicDetailHeaderCell {
			let isSheet = dismissSheet != nil
			shownHeader = MusicDetailHeaderCell.Content(destination: destination, model: model, heroGap: heroGap, isSheet: isSheet)
			header.configure(destination: destination, model: model, copied: feedbackTask != nil, heroGap: heroGap, isSheet: isSheet) { [weak self, destination] in
				guard self?.destination == destination else { return }
				self?.perform($0)
			}
		} else if let video = cell as? MusicVideoRowCell {
			let item = model.recommendedVideos[indexPath.item - 1]
			video.configure(item: item)
		}
		return cell
	}

	override func shouldSelectItem(at indexPath: IndexPath) -> Bool { indexPath.item > 0 }

	override func didSelectItem(at indexPath: IndexPath) {
		let index = indexPath.item - 1
		guard model.recommendedVideos.indices.contains(index) else { return }
		let item = model.recommendedVideos[index]
		guard let id = item.videoID else { return }
		perform(.video(.init(videoID: id, preview: .init(title: item.cleanTitle, coverURL: item.coverURL,
														ownerName: item.cleanOwnerName))))
	}
}

@MainActor
private final class MusicVideoRowCell: UICollectionViewCell {
	private static let coverSize = CGSize(width: 96, height: 54)

	private let coverBox = UIKitCoverBoxView()
	private let durationBadge = UIKitDurationBadge()
	private let titleLabel = UILabel()
	private let metaLine = UIKitMetaLineView()

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		isAccessibilityElement = true
		accessibilityTraits = .button

		coverBox.configureStyle(cornerRadius: AppRadius.thumbnail, scrim: .cardBottom, showsBorder: true)
		coverBox.translatesAutoresizingMaskIntoConstraints = false
		durationBadge.translatesAutoresizingMaskIntoConstraints = false
		coverBox.addSubview(durationBadge)

		titleLabel.numberOfLines = 2
		titleLabel.lineBreakMode = .byTruncatingTail
		titleLabel.textColor = .label
		titleLabel.adjustsFontForContentSizeCategory = true
		titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)

		let textStack = UIStackView(arrangedSubviews: [titleLabel, metaLine])
		textStack.axis = .vertical
		textStack.alignment = .fill
		textStack.spacing = 4
		textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		let row = UIStackView(arrangedSubviews: [coverBox, textStack])
		row.axis = .horizontal
		row.alignment = .center
		row.spacing = 12
		row.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(row)

		NSLayoutConstraint.activate([
			coverBox.widthAnchor.constraint(equalToConstant: Self.coverSize.width),
			coverBox.heightAnchor.constraint(equalToConstant: Self.coverSize.height),
			durationBadge.trailingAnchor.constraint(equalTo: coverBox.trailingAnchor, constant: -4),
			durationBadge.bottomAnchor.constraint(equalTo: coverBox.bottomAnchor, constant: -4),
			row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
			row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4),
			row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override var isHighlighted: Bool {
		didSet {
			let alpha: CGFloat = isHighlighted ? 0.65 : 1
			if UIAccessibility.isReduceMotionEnabled {
				contentView.alpha = alpha
			} else {
				UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
					self.contentView.alpha = alpha
				}
			}
		}
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		contentView.layer.removeAllAnimations()
		contentView.alpha = 1
		coverBox.resetCover()
	}

	func configure(item: MusicRecommendVideo) {
		titleLabel.font = UIKitFeedFont.systemFont(textStyle: .subheadline, weight: .medium, traitCollection: traitCollection)
		titleLabel.text = item.cleanTitle
		let metaFont = UIKitFeedFont.font(for: .cardMeta, traitCollection: traitCollection)
		metaLine.configure(ownerName: item.cleanOwnerName, viewCount: item.play ?? 0, font: metaFont, color: .secondaryLabel)
		let duration = item.duration ?? 0
		if duration > 0 {
			durationBadge.configure(text: FormatUtils.duration(duration), traits: traitCollection)
			durationBadge.isHidden = false
		} else {
			durationBadge.isHidden = true
		}
		if !item.coverURL.isEmpty {
			coverBox.setCover(request: UIKitCoverPipeline.request(
				urlString: item.coverURL.httpsURL,
				drawnBox: Self.coverSize,
				requestsServerCrop: true,
				scale: UIKitCoverPipeline.resolvedDisplayScale(for: self)
			))
		} else {
			coverBox.resetCover()
		}
		var parts = [item.cleanTitle]
		if !item.cleanOwnerName.isEmpty { parts.append(item.cleanOwnerName) }
		if let play = item.play { parts.append(FormatUtils.viewCount(play)) }
		if duration > 0 { parts.append(FormatUtils.duration(duration)) }
		accessibilityLabel = parts.joined(separator: ", ")
	}

	override func preferredLayoutAttributesFitting(_ layoutAttributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
		let width = layoutAttributes.size.width
		guard width.isFinite, width > 1 else { return layoutAttributes }
		let size = contentView.systemLayoutSizeFitting(
			CGSize(width: width, height: 0),
			withHorizontalFittingPriority: .required,
			verticalFittingPriority: .fittingSizeLevel
		)
		guard size.height.isFinite, size.height > 0 else { return layoutAttributes }
		layoutAttributes.size.height = ceil(size.height)
		return layoutAttributes
	}
}

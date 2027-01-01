import UIKit

@MainActor
final class PlayerChapterListController: UIViewController, UITableViewDataSource, UITableViewDelegate {
	private struct ActiveState: Equatable {
		let activeID: String?
		let isPlaying: Bool
		let canStepPrevious: Bool
		let canStepNext: Bool
	}

	private let player: PlayerViewModel
	private let source: PlayerViewModel.ChapterSource
	private let overlay: Bool
	private let tableView = UITableView(frame: .zero, style: .plain)
	private var overlayHeader: UIStackView?
	private var overlayTitleLabel: UILabel?
	private var previousOverlayButton: UIButton?
	private var nextOverlayButton: UIButton?
	private var previousBarItem: UIBarButtonItem?
	private var nextBarItem: UIBarButtonItem?
	private let chaptersBinder = ObservationBinder<[VideoChapter]?>()
	private let stateBinder = ObservationBinder<ActiveState>()
	private var chapters: [VideoChapter] = []
	private var activeState = ActiveState(activeID: nil, isPlaying: false, canStepPrevious: false, canStepNext: false)
	private var needsInitialScroll = true
	private var closed = false
	private nonisolated(unsafe) var lifecycleTokens: [NSObjectProtocol] = []
	var onClose: (() -> Void)?

	init(player: PlayerViewModel, overlay: Bool) {
		self.player = player
		source = player.chapterSource
		self.overlay = overlay
		super.init(nibName: nil, bundle: nil)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	deinit {
		for token in lifecycleTokens {
			NotificationCenter.default.removeObserver(token)
		}
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		title = String(localized: "Chapters")
		navigationItem.largeTitleDisplayMode = .never
		if overlay {
			overrideUserInterfaceStyle = .dark
			view.backgroundColor = .clear
			setupOverlayHeader()
		} else {
			view.backgroundColor = UINavigationController.readingSheetBackgroundColor
			setupNavigationItems()
		}
		setupTableView()
		setupLayout()
		registerLifecycleObservers()
		startObservation()
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		guard !closed else { return }
		chaptersBinder.resume()
		stateBinder.resume()
	}

	override func viewIsAppearing(_ animated: Bool) {
		super.viewIsAppearing(animated)
		scrollToActiveChapterIfNeeded(animated: false)
	}

	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
		chaptersBinder.suspend()
		stateBinder.suspend()
	}

	func detach() {
		closed = true
		onClose = nil
		for token in lifecycleTokens {
			NotificationCenter.default.removeObserver(token)
		}
		lifecycleTokens.removeAll()
		chaptersBinder.stop()
		stateBinder.stop()
	}

	private func close() {
		guard !closed else { return }
		let action = onClose
		detach()
		action?()
	}

	// MARK: - Setup

	private func setupNavigationItems() {
		navigationItem.leftBarButtonItem = UIBarButtonItem(
			systemItem: .close,
			primaryAction: UIAction { [weak self] _ in self?.close() }
		)
		let previous = makeStepBarItem(
			symbol: "chevron.up",
			label: String(localized: "Previous Chapter"),
			identifier: "player.chapters.previous"
		) { [weak self] in
			self?.step(.previous)
		}
		let next = makeStepBarItem(
			symbol: "chevron.down",
			label: String(localized: "Next Chapter"),
			identifier: "player.chapters.next"
		) { [weak self] in
			self?.step(.next)
		}
		previousBarItem = previous
		nextBarItem = next
	}

	private func makeStepBarItem(
		symbol: String,
		label: String,
		identifier: String,
		action: @escaping () -> Void
	) -> UIBarButtonItem {
		let item = UIBarButtonItem(
			image: UIImage(systemName: symbol),
			primaryAction: UIAction { _ in action() }
		)
		item.accessibilityLabel = label
		item.accessibilityIdentifier = identifier
		item.isEnabled = false
		return item
	}

	private func setupOverlayHeader() {
		let previous = makeOverlayStepButton(
			symbol: "chevron.up",
			label: String(localized: "Previous Chapter"),
			identifier: "player.chapters.previous"
		) { [weak self] in
			self?.step(.previous)
		}
		let next = makeOverlayStepButton(
			symbol: "chevron.down",
			label: String(localized: "Next Chapter"),
			identifier: "player.chapters.next"
		) { [weak self] in
			self?.step(.next)
		}
		previousOverlayButton = previous
		nextOverlayButton = next
		let header = PlayerDrawerNavigation.makeOverlayHeader(
			title: title,
			trailing: [previous, next],
			onClose: { [weak self] in self?.close() }
		)
		header.container.translatesAutoresizingMaskIntoConstraints = false
		overlayHeader = header.container
		overlayTitleLabel = header.titleLabel
	}

	private func makeOverlayStepButton(
		symbol: String,
		label: String,
		identifier: String,
		action: @escaping () -> Void
	) -> UIButton {
		let button = ContentActionButton(type: .custom)
		var config = UIButton.Configuration.plain()
		config.image = UIImage(
			systemName: symbol,
			withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
		)
		config.contentInsets = .zero
		config.baseForegroundColor = .white
		config.background.backgroundColor = .white.withAlphaComponent(0.12)
		let inset = (NavigationButtonStyle.hitSize - NavigationButtonStyle.discSize) / 2
		config.background.backgroundInsets = .init(top: inset, leading: inset, bottom: inset, trailing: inset)
		config.cornerStyle = .capsule
		button.configuration = config
		button.accessibilityLabel = label
		button.accessibilityIdentifier = identifier
		button.isEnabled = false
		button.translatesAutoresizingMaskIntoConstraints = false
		NSLayoutConstraint.activate([
			button.widthAnchor.constraint(equalToConstant: NavigationButtonStyle.hitSize),
			button.heightAnchor.constraint(equalToConstant: NavigationButtonStyle.hitSize),
		])
		button.addAction(UIAction { _ in action() }, for: .touchUpInside)
		return button
	}

	private func setupTableView() {
		tableView.backgroundColor = .clear
		tableView.separatorStyle = .none
		tableView.rowHeight = UITableView.automaticDimension
		tableView.estimatedRowHeight = 68
		tableView.contentInset = UIEdgeInsets(top: 4, left: 0, bottom: 16, right: 0)
		tableView.dataSource = self
		tableView.delegate = self
		tableView.register(PlayerChapterRowCell.self, forCellReuseIdentifier: PlayerChapterRowCell.reuseIdentifier)
		tableView.accessibilityIdentifier = "player.chapters.list"
		tableView.translatesAutoresizingMaskIntoConstraints = false
	}

	private func setupLayout() {
		view.addSubview(tableView)
		if let overlayHeader {
			view.addSubview(overlayHeader)
			NSLayoutConstraint.activate([
				overlayHeader.topAnchor.constraint(equalTo: view.topAnchor),
				overlayHeader.leadingAnchor.constraint(equalTo: view.leadingAnchor),
				overlayHeader.trailingAnchor.constraint(equalTo: view.trailingAnchor),
				tableView.topAnchor.constraint(equalTo: overlayHeader.bottomAnchor),
				tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
				tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
				tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
			])
		} else {
			NSLayoutConstraint.activate([
				tableView.topAnchor.constraint(equalTo: view.topAnchor),
				tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
				tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
				tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
			])
			setContentScrollView(tableView, for: .top)
		}
	}

	private func registerLifecycleObservers() {
		let nc = NotificationCenter.default
		lifecycleTokens = [
			nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
				MainActor.assumeIsolated {
					self?.chaptersBinder.suspend()
					self?.stateBinder.suspend()
				}
			},
			nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
				MainActor.assumeIsolated {
					guard let self, !self.closed, self.viewIfLoaded?.window != nil else { return }
					self.chaptersBinder.resume()
					self.stateBinder.resume()
				}
			},
		]
	}

	private func startObservation() {
		chaptersBinder.start(derive: { [player, source] in
			player.chapterSource == source ? player.videoChapters : nil
		}, apply: { [weak self] next, _ in
			guard let next else { self?.close(); return }
			self?.applyChapters(next)
		})
		guard !closed else { return }
		stateBinder.start(derive: { [player] in
			let list = player.videoChapters
			let time = player.displayTime
			let canSeek = player.canSeekChapters
			return ActiveState(
				activeID: VideoChapter.activeChapter(at: time, in: list)?.id,
				isPlaying: player.isPlaying,
				canStepPrevious: canSeek && VideoChapter.previousChapterTarget(at: time, in: list) != nil,
				canStepNext: canSeek && VideoChapter.nextChapterTarget(at: time, in: list) != nil
			)
		}, apply: { [weak self] next, _ in
			self?.applyActiveState(next)
		})
	}

	// MARK: - Updates

	private func applyChapters(_ next: [VideoChapter]) {
		let changed = chapters != next
		chapters = next
		updateTitle()
		updateStepControlsVisibility(isEmpty: next.isEmpty)
		if next.isEmpty {
			var empty = UIContentUnavailableConfiguration.empty()
			empty.text = String(localized: "No Chapters")
			empty.image = UIImage(systemName: "list.bullet.indent")
			contentUnavailableConfiguration = empty
		} else {
			contentUnavailableConfiguration = nil
		}
		if changed {
			tableView.reloadData()
			scrollToActiveChapterIfNeeded(animated: false)
		}
	}

	private func updateTitle() {
		let base = String(localized: "Chapters")
		let resolved: String
		if chapters.isEmpty {
			resolved = base
		} else if let activeID = activeState.activeID,
				  let index = chapters.firstIndex(where: { $0.id == activeID }) {
			resolved = "\(base) (\(index + 1)/\(chapters.count))"
		} else {
			resolved = "\(base) (\(chapters.count))"
		}
		title = resolved
		overlayTitleLabel?.text = resolved
	}

	private func updateStepControlsVisibility(isEmpty: Bool) {
		if overlay {
			previousOverlayButton?.isHidden = isEmpty
			nextOverlayButton?.isHidden = isEmpty
		} else if let previousBarItem, let nextBarItem {
			navigationItem.rightBarButtonItems = isEmpty ? nil : [nextBarItem, previousBarItem]
		}
	}

	private func applyActiveState(_ next: ActiveState) {
		let previousID = activeState.activeID
		let playingChanged = activeState.isPlaying != next.isPlaying
		activeState = next
		previousBarItem?.isEnabled = next.canStepPrevious
		nextBarItem?.isEnabled = next.canStepNext
		previousOverlayButton?.isEnabled = next.canStepPrevious
		nextOverlayButton?.isEnabled = next.canStepNext
		if previousID != next.activeID || playingChanged {
			if previousID != next.activeID { updateTitle() }
			refreshVisibleActiveHighlight()
			if previousID != next.activeID {
				scrollToActiveChapterIfNeeded(animated: false)
			}
		}
	}

	private func refreshVisibleActiveHighlight() {
		for indexPath in tableView.indexPathsForVisibleRows ?? [] {
			guard chapters.indices.contains(indexPath.row),
				  let cell = tableView.cellForRow(at: indexPath) as? PlayerChapterRowCell else { continue }
			let chapter = chapters[indexPath.row]
			cell.updateActive(
				chapter.id == activeState.activeID,
				playing: activeState.isPlaying,
				overlay: overlay
			)
		}
	}

	private func scrollToActiveChapterIfNeeded(animated: Bool) {
		guard needsInitialScroll,
			  viewIfLoaded?.window != nil,
			  !chapters.isEmpty else { return }
		guard let activeID = activeState.activeID,
			  let idx = chapters.firstIndex(where: { $0.id == activeID }) else { return }
		needsInitialScroll = false
		let path = IndexPath(row: idx, section: 0)
		tableView.layoutIfNeeded()
		tableView.scrollToRow(
			at: path,
			at: .middle,
			animated: animated && !UIAccessibility.isReduceMotionEnabled
		)
	}

	private func step(_ direction: VideoChapter.StepDirection) {
		guard !closed, source == player.chapterSource, chapters == player.videoChapters else { return }
		guard let target = player.jumpToAdjacentChapter(direction) else { return }
		UIImpactFeedbackGenerator(style: .light).impactOccurred()
		let nextState = ActiveState(
			activeID: target.id,
			isPlaying: player.isPlaying,
			canStepPrevious: VideoChapter.previousChapterTarget(at: target.from, in: chapters) != nil,
			canStepNext: VideoChapter.nextChapterTarget(at: target.from, in: chapters) != nil
		)
		applyActiveState(nextState)
		if let idx = chapters.firstIndex(where: { $0.id == target.id }) {
			tableView.scrollToRow(
				at: IndexPath(row: idx, section: 0),
				at: .middle,
				animated: !UIAccessibility.isReduceMotionEnabled
			)
		}
	}

	// MARK: - UITableViewDataSource & Delegate

	func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		chapters.count
	}

	func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
		guard let cell = tableView.dequeueReusableCell(
			withIdentifier: PlayerChapterRowCell.reuseIdentifier,
			for: indexPath
		) as? PlayerChapterRowCell else {
			return UITableViewCell()
		}
		let chapter = chapters[indexPath.row]
		cell.configure(
			chapter: chapter,
			index: indexPath.row,
			isActive: chapter.id == activeState.activeID,
			playing: activeState.isPlaying,
			overlay: overlay
		)
		return cell
	}

	func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
		tableView.deselectRow(at: indexPath, animated: true)
		guard !closed, source == player.chapterSource, chapters.indices.contains(indexPath.row),
			  chapters == player.videoChapters, player.jumpToChapter(chapters[indexPath.row]) else { return }
		UIImpactFeedbackGenerator(style: .light).impactOccurred()
		close()
	}
}

@MainActor
private final class PlayerChapterRowCell: UITableViewCell {
	static let reuseIdentifier = "PlayerChapterRowCell"
	private static let thumbSize = CGSize(width: 96, height: 54)

	private let number = UILabel()
	private let waveform = UIImageView(image: UIImage(systemName: "waveform"))
	private let cover = UIKitCoverBoxView()
	private let titleLabel = UILabel()
	private let timeLabel = UILabel()
	private let row = UIStackView()
	private var overlay = false

	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		selectionStyle = .none
		isAccessibilityElement = true

		number.textAlignment = .center
		number.textColor = .secondaryLabel
		number.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(
			for: .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
		)
		number.adjustsFontForContentSizeCategory = true
		number.adjustsFontSizeToFitWidth = true
		number.minimumScaleFactor = 0.6

		waveform.contentMode = .center
		waveform.tintColor = .biliAccent
		waveform.translatesAutoresizingMaskIntoConstraints = false
		number.addSubview(waveform)

		cover.configureStyle(cornerRadius: AppRadius.thumbnail, scrim: .none, showsBorder: false)
		cover.translatesAutoresizingMaskIntoConstraints = false

		titleLabel.numberOfLines = 2
		titleLabel.adjustsFontForContentSizeCategory = true
		titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		timeLabel.numberOfLines = 1
		timeLabel.adjustsFontForContentSizeCategory = true
		timeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		let textStack = UIStackView(arrangedSubviews: [titleLabel, timeLabel])
		textStack.axis = .vertical
		textStack.spacing = 4
		textStack.alignment = .leading

		for view in [number, cover, textStack] as [UIView] {
			row.addArrangedSubview(view)
		}
		row.axis = .horizontal
		row.alignment = .center
		row.spacing = 12
		row.isLayoutMarginsRelativeArrangement = true
		row.insetsLayoutMarginsFromSafeArea = false
		row.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(row)

		NSLayoutConstraint.activate([
			row.topAnchor.constraint(equalTo: contentView.topAnchor),
			row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
			row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
			number.widthAnchor.constraint(equalToConstant: 24),
			waveform.centerXAnchor.constraint(equalTo: number.centerXAnchor),
			waveform.centerYAnchor.constraint(equalTo: number.centerYAnchor),
			cover.widthAnchor.constraint(equalToConstant: Self.thumbSize.width),
			cover.heightAnchor.constraint(equalToConstant: Self.thumbSize.height),
		])

		registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (cell: PlayerChapterRowCell, _) in
			cell.updateWrapping()
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override func prepareForReuse() {
		super.prepareForReuse()
		cover.resetCover()
		cover.isHidden = true
		waveform.removeAllSymbolEffects()
	}

	private func updateWrapping() {
		let largeText = overlay && traitCollection.preferredContentSizeCategory.isAccessibilityCategory
		titleLabel.numberOfLines = largeText ? 0 : 2
	}

	func configure(
		chapter: VideoChapter,
		index: Int,
		isActive: Bool,
		playing: Bool,
		overlay: Bool
	) {
		self.overlay = overlay
		updateWrapping()
		row.directionalLayoutMargins = .init(
			top: overlay ? 10 : 8,
			leading: 16,
			bottom: overlay ? 10 : 8,
			trailing: 16
		)
		row.setCustomSpacing(overlay ? 6 : 10, after: number)

		number.text = "\(index + 1)"
		titleLabel.text = chapter.title
		let start = FormatUtils.duration(Int(chapter.from))
		if chapter.to > chapter.from {
			let end = FormatUtils.duration(Int(chapter.to))
			timeLabel.text = "\(start) - \(end)"
		} else {
			timeLabel.text = start
		}

		if let rawURL = chapter.imgURL, !rawURL.isEmpty {
			cover.isHidden = false
			cover.setCover(request: UIKitCoverPipeline.request(
				urlString: rawURL,
				drawnBox: Self.thumbSize,
				scale: UIKitCoverPipeline.resolvedDisplayScale(for: cover)
			))
		} else {
			cover.resetCover()
			cover.isHidden = true
		}

		updateActive(isActive, playing: playing, overlay: overlay)
		accessibilityLabel = "\(start) \(chapter.title)"
	}

	func updateActive(_ isActive: Bool, playing: Bool, overlay: Bool) {
		self.overlay = overlay
		let accent = UIColor.biliAccent
		number.textColor = isActive ? .clear : .secondaryLabel
		waveform.isHidden = !isActive
		waveform.tintColor = accent
		waveform.removeAllSymbolEffects()
		if isActive, playing, !UIAccessibility.isReduceMotionEnabled {
			waveform.addSymbolEffect(.variableColor.iterative, options: .repeating)
		}

		titleLabel.font = UIKitFeedFont.font(for: .libraryRowTitle, weight: isActive ? .semibold : .medium, traitCollection: traitCollection)
		let timePoint = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection).pointSize
		timeLabel.font = .monospacedDigitSystemFont(ofSize: timePoint, weight: .regular)
		titleLabel.textColor = isActive ? accent : .label
		timeLabel.textColor = .secondaryLabel

		var background = UIBackgroundConfiguration.clear()
		background.backgroundInsets = .init(top: 2, leading: 8, bottom: 2, trailing: 8)
		background.cornerRadius = 12
		let activeFill: UIColor = overlay
			? UIColor.white.withAlphaComponent(0.10)
			: UIColor.label.withAlphaComponent(0.06)
		background.backgroundColor = isActive ? activeFill : .clear
		backgroundConfiguration = background
		accessibilityTraits = isActive ? [.button, .selected] : .button
	}

	override func setHighlighted(_ highlighted: Bool, animated: Bool) {
		super.setHighlighted(highlighted, animated: animated)
		let apply = { self.row.alpha = highlighted ? 0.65 : 1 }
		if animated && !UIAccessibility.isReduceMotionEnabled {
			UIView.animate(withDuration: 0.14, animations: apply)
		} else {
			apply()
		}
	}
}

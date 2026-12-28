import UIKit

@MainActor
final class PlayerChapterListController: UIViewController, UITableViewDataSource, UITableViewDelegate {
	private struct ActiveState: Equatable {
		let activeID: String?
		let canStepPrevious: Bool
		let canStepNext: Bool
	}

	private let player: PlayerViewModel
	private let source: PlayerViewModel.ChapterSource
	private let overlay: Bool
	private let stepBar = UIStackView()
	private let previousButton = UIButton(type: .system)
	private let nextButton = UIButton(type: .system)
	private let divider = UIView()
	private let tableView = UITableView(frame: .zero, style: .plain)
	private let chaptersBinder = ObservationBinder<[VideoChapter]?>()
	private let stateBinder = ObservationBinder<ActiveState>()
	private var chapters: [VideoChapter] = []
	private var activeState = ActiveState(activeID: nil, canStepPrevious: false, canStepNext: false)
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
		navigationItem.rightBarButtonItem = UIBarButtonItem(
			systemItem: .close,
			primaryAction: UIAction { [weak self] _ in self?.close() }
		)
		view.backgroundColor = overlay ? .clear : .systemBackground
		setupStepBar()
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

	private func setupStepBar() {
		stepBar.axis = .horizontal
		stepBar.distribution = .fillEqually
		stepBar.spacing = AppSpacing.element
		stepBar.translatesAutoresizingMaskIntoConstraints = false

		configureStepButton(
			previousButton,
			title: String(localized: "Previous Chapter"),
			symbol: "backward.end.fill",
			imagePlacement: .leading,
			identifier: "player.chapters.previous"
		) { [weak self] in
			self?.step(.previous)
		}
		configureStepButton(
			nextButton,
			title: String(localized: "Next Chapter"),
			symbol: "forward.end.fill",
			imagePlacement: .trailing,
			identifier: "player.chapters.next"
		) { [weak self] in
			self?.step(.next)
		}

		stepBar.addArrangedSubview(previousButton)
		stepBar.addArrangedSubview(nextButton)
		divider.backgroundColor = overlay ? UIColor.white.withAlphaComponent(0.12) : .separator
		divider.translatesAutoresizingMaskIntoConstraints = false
	}

	private func configureStepButton(
		_ button: UIButton,
		title: String,
		symbol: String,
		imagePlacement: NSDirectionalRectEdge,
		identifier: String,
		action: @escaping () -> Void
	) {
		var config = UIButton.Configuration.filled()
		config.cornerStyle = .medium
		config.baseBackgroundColor = overlay ? UIColor.white.withAlphaComponent(0.12) : .tertiarySystemFill
		config.baseForegroundColor = overlay ? .white : .label
		config.title = title
		config.titleLineBreakMode = .byTruncatingTail
		config.image = UIImage(
			systemName: symbol,
			withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
		)
		config.imagePlacement = imagePlacement
		config.imagePadding = 6
		config.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 10, bottom: 9, trailing: 10)
		config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { [weak self] incoming in
			guard let self else { return incoming }
			var out = incoming
			out.font = UIKitFeedFont.font(for: .controlLabel, weight: .medium, traitCollection: self.traitCollection)
			return out
		}
		button.configuration = config
		button.accessibilityIdentifier = identifier
		button.addAction(UIAction { _ in action() }, for: .touchUpInside)
	}

	private func setupTableView() {
		tableView.backgroundColor = .clear
		tableView.separatorStyle = .none
		tableView.rowHeight = UITableView.automaticDimension
		tableView.estimatedRowHeight = 72
		tableView.contentInset = UIEdgeInsets(top: 6, left: 0, bottom: 16, right: 0)
		tableView.dataSource = self
		tableView.delegate = self
		tableView.register(PlayerChapterRowCell.self, forCellReuseIdentifier: PlayerChapterRowCell.reuseIdentifier)
		tableView.accessibilityIdentifier = "player.chapters.list"
		tableView.translatesAutoresizingMaskIntoConstraints = false
	}

	private func setupLayout() {
		view.addSubview(stepBar)
		view.addSubview(divider)
		view.addSubview(tableView)
		let guide = view.safeAreaLayoutGuide
		NSLayoutConstraint.activate([
			stepBar.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
			stepBar.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),
			stepBar.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),
			divider.topAnchor.constraint(equalTo: stepBar.bottomAnchor, constant: 10),
			divider.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			divider.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			divider.heightAnchor.constraint(equalToConstant: AppStroke.hairlineWidth),
			tableView.topAnchor.constraint(equalTo: divider.bottomAnchor),
			tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
		])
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
		stepBar.isHidden = next.isEmpty
		divider.isHidden = next.isEmpty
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

	private func applyActiveState(_ next: ActiveState) {
		let previousID = activeState.activeID
		activeState = next
		previousButton.isEnabled = next.canStepPrevious
		nextButton.isEnabled = next.canStepNext
		previousButton.alpha = next.canStepPrevious ? 1 : 0.42
		nextButton.alpha = next.canStepNext ? 1 : 0.42
		if previousID != next.activeID {
			refreshVisibleActiveHighlight()
			scrollToActiveChapterIfNeeded(animated: false)
		}
	}

	private func refreshVisibleActiveHighlight() {
		let accent = UIColor.biliAccent
		for indexPath in tableView.indexPathsForVisibleRows ?? [] {
			guard chapters.indices.contains(indexPath.row),
				  let cell = tableView.cellForRow(at: indexPath) as? PlayerChapterRowCell else { continue }
			let chapter = chapters[indexPath.row]
			cell.updateActive(chapter.id == activeState.activeID, accent: accent, overlay: overlay)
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
		let nextState = ActiveState(
			activeID: target.id,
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
			isActive: chapter.id == activeState.activeID,
			accent: .biliAccent,
			overlay: overlay,
			scale: traitCollection.displayScale
		)
		return cell
	}

	func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
		tableView.deselectRow(at: indexPath, animated: true)
		guard !closed, source == player.chapterSource, chapters.indices.contains(indexPath.row),
			  chapters == player.videoChapters, player.jumpToChapter(chapters[indexPath.row]) else { return }
		close()
	}
}

@MainActor
private final class PlayerChapterRowCell: UITableViewCell {
	static let reuseIdentifier = "PlayerChapterRowCell"
	private static let thumbSize = CGSize(width: 88, height: 50)

	private let card = UIView()
	private let rowStack = UIStackView()
	private let thumbnail = UIImageView()
	private let textStack = UIStackView()
	private let titleLabel = UILabel()
	private let timeLabel = UILabel()
	private var activeCoverRequest: UIKitCoverPipeline.CoverRequest?

	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		selectionStyle = .none

		card.layer.cornerRadius = AppRadius.card
		card.layer.cornerCurve = .continuous
		card.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(card)

		rowStack.axis = .horizontal
		rowStack.alignment = .center
		rowStack.spacing = 10
		rowStack.translatesAutoresizingMaskIntoConstraints = false
		card.addSubview(rowStack)

		thumbnail.layer.cornerRadius = AppRadius.control
		thumbnail.layer.cornerCurve = .continuous
		thumbnail.clipsToBounds = true
		thumbnail.contentMode = .scaleAspectFill
		thumbnail.translatesAutoresizingMaskIntoConstraints = false
		NSLayoutConstraint.activate([
			thumbnail.widthAnchor.constraint(equalToConstant: Self.thumbSize.width),
			thumbnail.heightAnchor.constraint(equalToConstant: Self.thumbSize.height),
		])

		textStack.axis = .vertical
		textStack.spacing = 4
		textStack.alignment = .leading

		titleLabel.numberOfLines = 2
		titleLabel.adjustsFontForContentSizeCategory = true
		timeLabel.numberOfLines = 1
		timeLabel.adjustsFontForContentSizeCategory = true

		textStack.addArrangedSubview(titleLabel)
		textStack.addArrangedSubview(timeLabel)

		rowStack.addArrangedSubview(thumbnail)
		rowStack.addArrangedSubview(textStack)

		NSLayoutConstraint.activate([
			card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
			card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4),
			card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12),
			card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
			rowStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
			rowStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
			rowStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
			rowStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override func prepareForReuse() {
		super.prepareForReuse()
		UIKitCoverPipeline.cancel(on: thumbnail, activeRequest: &activeCoverRequest)
		thumbnail.isHidden = true
	}

	func configure(
		chapter: VideoChapter,
		isActive: Bool,
		accent: UIColor,
		overlay: Bool,
		scale: CGFloat
	) {
		titleLabel.text = chapter.title
		let start = FormatUtils.duration(Int(chapter.from))
		if chapter.to > chapter.from {
			let end = FormatUtils.duration(Int(chapter.to))
			timeLabel.text = "\(start) - \(end)"
		} else {
			timeLabel.text = start
		}

		if let rawURL = chapter.imgURL, !rawURL.isEmpty {
			thumbnail.isHidden = false
			let request = UIKitCoverPipeline.request(
				urlString: rawURL,
				drawnBox: Self.thumbSize,
				scale: scale
			)
			UIKitCoverPipeline.apply(
				to: thumbnail,
				request: request,
				activeRequest: &activeCoverRequest
			)
		} else {
			UIKitCoverPipeline.cancel(on: thumbnail, activeRequest: &activeCoverRequest)
			thumbnail.isHidden = true
		}

		updateActive(isActive, accent: accent, overlay: overlay)
		accessibilityLabel = "\(start) \(chapter.title)"
	}

	func updateActive(_ isActive: Bool, accent: UIColor, overlay: Bool) {
		titleLabel.font = UIKitFeedFont.systemFont(
			textStyle: .subheadline,
			weight: isActive ? .semibold : .medium,
			traitCollection: traitCollection
		)
		let timePoint = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection).pointSize
		timeLabel.font = .monospacedDigitSystemFont(ofSize: timePoint, weight: isActive ? .semibold : .regular)
		titleLabel.textColor = isActive ? accent : (overlay ? .white : .label)
		timeLabel.textColor = isActive ? accent : (overlay ? UIColor.white.withAlphaComponent(0.68) : .secondaryLabel)
		if isActive {
			card.backgroundColor = accent.withAlphaComponent(overlay ? 0.18 : 0.12)
			card.layer.borderWidth = 1
			card.layer.borderColor = accent.withAlphaComponent(0.45).cgColor
		} else {
			card.backgroundColor = overlay ? UIColor.white.withAlphaComponent(0.06) : .secondarySystemBackground
			card.layer.borderWidth = 0
			card.layer.borderColor = nil
		}
		accessibilityTraits = isActive ? [.button, .selected] : .button
	}
}

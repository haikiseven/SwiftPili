import Observation
import UIKit

extension PlaybackQueueContext {
	func reorderAction(isEditing: Bool) -> (title: String, symbol: String) {
		if isOfflineQueue {
			return isEditing ? (String(localized: "Done"), "checkmark")
				: (String(localized: "Reorder Queue"), "line.3.horizontal")
		}
		return (isEditing ? String(localized: "Done Reordering") : String(localized: "Reorder"), "arrow.up.arrow.down")
	}
}

@MainActor
final class PlaylistDrawerController: UITableViewController {
	private let player: PlayerViewModel
	private var queue: PlaybackQueueContext?
	private var playing = false
	private var needsInitialScroll = true
	private var closed = false
	private weak var overlayHeader: UIStackView?
	private var overlayExitAction: UIAction?
	private var overlayOrderItem: UIBarButtonItem?
	var onClose: (() -> Void)?
	var embeddedInPanel = false
	private var displayedOrder: OfflinePlaylistOrderOption?

	init(player: PlayerViewModel) {
		self.player = player
		super.init(style: .plain)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		tableView.backgroundColor = .clear
		tableView.separatorStyle = .none
		tableView.contentInset = UIEdgeInsets(top: 4, left: 0, bottom: 16, right: 0)
		tableView.rowHeight = UITableView.automaticDimension
		tableView.estimatedRowHeight = 76
		tableView.register(PlaylistDrawerCell.self, forCellReuseIdentifier: "item")
		observeQueue()
	}

	override func viewIsAppearing(_ animated: Bool) {
		super.viewIsAppearing(animated)
		guard needsInitialScroll, let queue, queue.currentItem != nil else { return }
		needsInitialScroll = false
		tableView.scrollToRow(at: IndexPath(row: queue.currentIndex, section: 0), at: .middle, animated: false)
	}

	private var currentQueue: PlaybackQueueContext? { player.activeDrawerQueue ?? player.activePlaylistQueue }

	private func observeQueue() {
		guard !closed else { return }
		let (next, isPlaying, nextOrder) = withObservationTracking {
			let current = currentQueue
			let order = current.flatMap { queue in
				queue.isOfflineQueue ? OfflinePlaylistOrderOption.current(
					playbackOrder: player.playbackOrder, playlistOrderMode: queue.playlistOrderMode
				) : nil
			}
			return (current, player.isPlaying, order)
		} onChange: { [weak self] in
			Task { @MainActor in self?.observeQueue() }
		}
		let previous = queue
		queue = next
		playing = isPlaying
		if previous?.kind != next?.kind || next?.isMutableQueue != true {
			if isEditing { setEditing(false, animated: false) }
		}
		if next == nil {
			var empty = UIContentUnavailableConfiguration.empty()
			empty.text = String(localized: "Playlist Ended")
			empty.image = UIImage(systemName: "list.bullet.rectangle")
			contentUnavailableConfiguration = empty
		} else {
			contentUnavailableConfiguration = nil
		}
		let orderChanged = displayedOrder != nextOrder
		displayedOrder = nextOrder
		if previous == nil || previous != next || orderChanged { updateNavigation() }
		if previous?.items != next?.items || previous?.kind != next?.kind {
			tableView.reloadData()
		} else {
			refreshVisibleRows()
		}
		if previous != nil, next == nil, !embeddedInPanel { close() }
	}

	func detach() {
		closed = true
		onClose = nil
	}

	private func close() {
		guard !closed else { return }
		let action = onClose
		detach()
		action?()
	}

	@objc func done() {
		if isEditing { setEditing(false, animated: true) } else { close() }
	}

	override func setEditing(_ editing: Bool, animated: Bool) {
		super.setEditing(editing && queue?.isMutableQueue == true, animated: animated)
		updateNavigation()
	}

	func makeOverlay() -> UIViewController {
		let container = UIViewController()
		let header = UIStackView()
		header.spacing = 8
		header.alignment = .center
		header.isLayoutMarginsRelativeArrangement = true
		header.insetsLayoutMarginsFromSafeArea = false
		header.directionalLayoutMargins = .init(top: 12, leading: 16, bottom: 12, trailing: 16)
		let divider = UIView()
		divider.backgroundColor = .white.withAlphaComponent(0.12)
		divider.translatesAutoresizingMaskIntoConstraints = false
		container.addChild(self)
		loadViewIfNeeded()
		tableView.separatorStyle = .none
		overlayHeader = header
		updateOverlayHeader(header)
		let list = view!
		for item in [header, divider, list] {
			item.translatesAutoresizingMaskIntoConstraints = false
			container.view.addSubview(item)
		}
		let bounds = container.view!
		NSLayoutConstraint.activate([
			header.leadingAnchor.constraint(equalTo: bounds.leadingAnchor),
			header.trailingAnchor.constraint(equalTo: bounds.trailingAnchor),
			header.topAnchor.constraint(equalTo: bounds.topAnchor),
			divider.leadingAnchor.constraint(equalTo: bounds.leadingAnchor),
			divider.trailingAnchor.constraint(equalTo: bounds.trailingAnchor),
			divider.topAnchor.constraint(equalTo: header.bottomAnchor),
			AppDivider.constraint(for: divider),
			list.topAnchor.constraint(equalTo: divider.bottomAnchor),
			list.leadingAnchor.constraint(equalTo: bounds.leadingAnchor),
			list.trailingAnchor.constraint(equalTo: bounds.trailingAnchor),
			list.bottomAnchor.constraint(equalTo: bounds.bottomAnchor)
		])
		didMove(toParent: container)
		return container
	}

	private func updateOverlayHeader(_ header: UIStackView) {
		header.arrangedSubviews.forEach { $0.removeFromSuperview() }
		header.spacing = 0
		let font = UIFont.preferredFont(forTextStyle: .headline)
		let label = UILabel()
		label.text = title
		label.textColor = .white
		label.font = font
		label.accessibilityTraits.insert(.header)
		label.lineBreakMode = .byTruncatingMiddle
		label.adjustsFontForContentSizeCategory = true
		label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		label.setContentHuggingPriority(.defaultLow, for: .horizontal)
		header.addArrangedSubview(label)
		header.setCustomSpacing(8, after: label)
		if let item = overlayOrderItem, let menu = item.menu {
			let order = UIButton(type: .system)
			order.setImage(item.image, for: .normal)
			order.tintColor = .white
			order.menu = menu
			order.showsMenuAsPrimaryAction = true
			order.accessibilityLabel = item.accessibilityLabel
			order.accessibilityValue = item.accessibilityValue
			header.addArrangedSubview(order)
		}
		if let action = overlayExitAction {
			let exit = UIButton(type: .system, primaryAction: action)
			exit.setImage(nil, for: .normal)
			exit.setTitle(String(localized: "Exit Playlist"), for: .normal)
			exit.tintColor = .systemRed
			exit.titleLabel?.font = UIFontMetrics(forTextStyle: .caption1)
				.scaledFont(for: .systemFont(ofSize: 12, weight: .semibold))
			exit.titleLabel?.adjustsFontForContentSizeCategory = true
			exit.accessibilityIdentifier = "playlistDrawer.exit"
			header.addArrangedSubview(exit)
			header.setCustomSpacing(4, after: exit)
		}
		let finish = ContentActionButton(type: .custom)
		if isEditing {
			finish.setTitle(String(localized: "Done"), for: .normal)
			finish.setTitleColor(.biliAccent, for: .normal)
			finish.titleLabel?.font = font
			finish.titleLabel?.adjustsFontForContentSizeCategory = true
		} else {
			NavigationButtonStyle.configureClose(finish, overlay: true)
		}
		finish.addTarget(self, action: #selector(done), for: .touchUpInside)
		header.addArrangedSubview(finish)
		for case let button as UIButton in header.arrangedSubviews {
			button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
			button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
		}
	}

	struct MenuIdentity: Equatable {
		let kind: PlaybackQueueContext.Kind
		let itemIDs: [String]

		init(_ queue: PlaybackQueueContext) {
			kind = queue.kind
			itemIDs = queue.items.map(\.id)
		}

		func matches(_ live: PlaybackQueueContext?) -> Bool {
			guard let live, live.kind == kind else { return false }
			return itemIDs.elementsEqual(live.items.lazy.map(\.id))
		}
	}

	private func updateNavigation() {
		defer { if let overlayHeader { updateOverlayHeader(overlayHeader) } }
		title = queue.map { "\($0.drawerTitle) (\($0.displayIndex)/\($0.totalCount))" } ?? String(localized: "Episodes")
		navigationItem.largeTitleDisplayMode = .never
		let done = UIBarButtonItem(barButtonSystemItem: isEditing ? .done : .close, target: self, action: #selector(done))
		overlayExitAction = nil
		overlayOrderItem = nil
		if embeddedInPanel {
			navigationItem.leftBarButtonItem = nil
			navigationItem.rightBarButtonItems = isEditing ? [done] : []
		} else if isEditing {
			navigationItem.leftBarButtonItem = nil
			navigationItem.rightBarButtonItems = [done]
		} else {
			navigationItem.leftBarButtonItem = done
			navigationItem.rightBarButtonItems = []
		}
		guard let queue, queue.isMutableQueue else { return }
		let identity = MenuIdentity(queue)
		let exitAction: UIAction? = queue.isPlaylist ? UIAction(
			title: String(localized: "Exit Playlist"),
			image: UIImage(systemName: "rectangle.portrait.and.arrow.right"),
			attributes: .destructive
		) { [weak self] _ in
			guard let self, !self.closed, identity.matches(self.currentQueue) else { return }
			UIImpactFeedbackGenerator(style: .medium).impactOccurred()
			self.player.exitPlaylistMode()
			self.close()
		} : nil
		exitAction?.accessibilityIdentifier = "playlistDrawer.exit"
		overlayExitAction = exitAction
		let modes: [UIAction]
		if let displayedOrder, queue.isOfflineQueue {
			modes = OfflinePlaylistOrderOption.allCases.map { option in
				let action = UIAction(title: option.label, image: UIImage(systemName: option.systemImage),
									  state: option == displayedOrder ? .on : .off) { [weak self] _ in
					guard let self, !closed, identity.matches(currentQueue) else { return }
					UIImpactFeedbackGenerator(style: .light).impactOccurred()
					player.setOfflineOrder(option)
				}
				action.accessibilityIdentifier = "playlistDrawer.mode.\(option.rawValue)"
				return action
			}
		} else {
			modes = PlaylistOrderMode.allCases.map { mode in
				let action = UIAction(title: mode.label, image: UIImage(systemName: mode.systemImage),
									  state: mode == queue.playlistOrderMode ? .on : .off) { [weak self] _ in
					guard let self, !self.closed, identity.matches(self.currentQueue) else { return }
					UIImpactFeedbackGenerator(style: .light).impactOccurred()
					self.player.setPlaylistOrderMode(mode)
				}
				action.accessibilityIdentifier = "playlistDrawer.mode.\(mode.rawValue)"
				return action
			}
		}
		let action = queue.reorderAction(isEditing: isEditing)
		let reorder = UIAction(title: action.title, image: UIImage(systemName: action.symbol)) { [weak self] _ in
			guard let self, !self.closed, identity.matches(self.currentQueue) else { return }
			UIImpactFeedbackGenerator(style: .light).impactOccurred()
			self.setEditing(!self.isEditing, animated: true)
		}
		reorder.accessibilityIdentifier = "playlistDrawer.reorder"
		let orderModesMenu = UIMenu(options: [.displayInline, .singleSelection], children: modes)
		let combinedOrderItem = UIBarButtonItem(
			image: UIImage(systemName: displayedOrder?.systemImage ?? queue.playlistOrderMode.systemImage),
			menu: UIMenu(children: [orderModesMenu, reorder])
		)
		combinedOrderItem.accessibilityLabel = String(localized: "Playback Order")
		combinedOrderItem.accessibilityValue = displayedOrder?.label ?? queue.playlistOrderMode.label
		overlayOrderItem = combinedOrderItem
		if embeddedInPanel {
			navigationItem.rightBarButtonItems = isEditing ? [done, combinedOrderItem] : [combinedOrderItem]
		} else if isEditing {
			navigationItem.rightBarButtonItems = [done]
		} else if let exitAction {
			let orderOnly = UIBarButtonItem(
				image: UIImage(systemName: displayedOrder?.systemImage ?? queue.playlistOrderMode.systemImage),
				menu: UIMenu(options: .singleSelection, children: modes)
			)
			orderOnly.accessibilityLabel = String(localized: "Playback Order")
			orderOnly.accessibilityValue = displayedOrder?.label ?? queue.playlistOrderMode.label
			let more = UIBarButtonItem(
				image: UIImage(systemName: "ellipsis.circle"),
				menu: UIMenu(children: [reorder, UIMenu(options: .displayInline, children: [exitAction])])
			)
			more.accessibilityLabel = NavigationButtonStyle.moreLabel
			navigationItem.rightBarButtonItems = [more, orderOnly]
		} else {
			navigationItem.rightBarButtonItems = [combinedOrderItem]
		}
	}

	override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		queue?.totalCount ?? 0
	}

	override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
		let cell = tableView.dequeueReusableCell(withIdentifier: "item", for: indexPath)
		configure(cell, at: indexPath)
		return cell
	}

	private func refreshVisibleRows() {
		for cell in tableView.visibleCells {
			if let path = tableView.indexPath(for: cell) { configure(cell, at: path) }
		}
	}

	private func configure(_ cell: UITableViewCell, at path: IndexPath) {
		guard let queue, queue.items.indices.contains(path.row) else { return }
		(cell as? PlaylistDrawerCell)?.configure(queue: queue, index: path.row, playing: playing,
												overlay: overlayHeader != nil, horizontalInset: 16,
												roundedHighlight: true)
	}

	private func displayedItem(at path: IndexPath) -> PlaybackQueueItem? {
		guard !closed, let queue, let live = currentQueue, live.kind == queue.kind,
			  queue.items.indices.contains(path.row), live.items.indices.contains(path.row),
			  live.items[path.row].id == queue.items[path.row].id else { return nil }
		return live.items[path.row]
	}

	override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
		tableView.deselectRow(at: indexPath, animated: false)
		guard !isEditing, let item = displayedItem(at: indexPath) else { return }
		UIImpactFeedbackGenerator(style: .light).impactOccurred()
		if let payload = item.offlinePayload,
		   !OfflinePlaybackAssetValidator.allows(videoURL: payload.videoURL, audioURL: payload.audioURL) {
			AppNoticeCenter.shared.showError(String(localized: "Downloaded files are missing or corrupt."))
			return
		}
		if player.jumpToDrawerQueueItem(id: item.id), !embeddedInPanel { close() }
	}

	override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
		queue?.isMutableQueue == true && displayedItem(at: indexPath) != nil
	}

	override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
		self.tableView(tableView, canEditRowAt: indexPath)
	}

	override func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle,
							forRowAt indexPath: IndexPath) {
		guard editingStyle == .delete, queue?.isMutableQueue == true,
			  let item = displayedItem(at: indexPath) else { return }
		player.removePlaylistItem(id: item.id)
	}

	override func tableView(_ tableView: UITableView, moveRowAt source: IndexPath, to destination: IndexPath) {
		guard !closed, let queue, queue.isMutableQueue, queue == currentQueue,
			  queue.items.indices.contains(source.row), queue.items.indices.contains(destination.row) else {
			Task { @MainActor [weak self] in self?.tableView.reloadData() }
			return
		}
		// UIKit reports the final row; the queue expects an insertion offset before removal.
		let offset = destination.row + (source.row < destination.row ? 1 : 0)
		player.movePlaylistItems(fromOffsets: IndexSet(integer: source.row), toOffset: offset)
		self.queue = currentQueue
		updateNavigation()
	}
}

final class PlaylistDrawerCell: UITableViewCell {
	private let number = UILabel()
	private let waveform = UIImageView(image: UIImage(systemName: "waveform"))
	private let cover = UIKitCoverBoxView()
	private let placeholder = UIImageView(image: UIImage(systemName: "play.fill"))
	private let duration = UILabel()
	private let name = UILabel()
	private let subtitle = UILabel()
	private let badge = UILabel()
	private let part = UILabel()
	private let partRow = UIStackView()
	private let row = UIStackView()
	private var overlay = false
	private var roundedHighlight = false
	private var horizontalInset: CGFloat = 14
	var preservesExternalBackground = false

	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
		isAccessibilityElement = true
		number.textAlignment = .center
		number.textColor = .secondaryLabel
		number.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(
			for: .monospacedDigitSystemFont(ofSize: 12, weight: .medium))
		number.adjustsFontSizeToFitWidth = true
		number.minimumScaleFactor = 0.6
		waveform.contentMode = .center
		number.addSubview(waveform)
		waveform.translatesAutoresizingMaskIntoConstraints = false
		cover.configureStyle(cornerRadius: AppRadius.thumbnail, scrim: .none, showsBorder: false)
		placeholder.tintColor = .tertiaryLabel
		cover.addSubview(placeholder)
		placeholder.translatesAutoresizingMaskIntoConstraints = false
		duration.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(
			for: .monospacedDigitSystemFont(ofSize: 11, weight: .semibold))
		duration.textColor = .white
		duration.backgroundColor = .black.withAlphaComponent(0.72)
		duration.layer.cornerRadius = AppRadius.badge
		duration.clipsToBounds = true
		duration.adjustsFontSizeToFitWidth = true
		cover.addSubview(duration)
		duration.translatesAutoresizingMaskIntoConstraints = false

		name.numberOfLines = 2
		subtitle.font = .preferredFont(forTextStyle: .caption1)
		subtitle.textColor = .secondaryLabel
		part.font = .preferredFont(forTextStyle: .caption2)
		part.textColor = .secondaryLabel
		badge.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .monospacedDigitSystemFont(ofSize: 11, weight: .semibold))
		badge.layer.cornerRadius = 7
		badge.clipsToBounds = true
		badge.setContentHuggingPriority(.required, for: .horizontal)
		badge.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
		for label in [number, duration, name, subtitle, part, badge] { label.adjustsFontForContentSizeCategory = true }
		for label in [name, subtitle, part] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
		partRow.spacing = 5
		partRow.addArrangedSubview(badge)
		partRow.addArrangedSubview(part)
		let labels = UIStackView(arrangedSubviews: [name, partRow, subtitle])
		labels.axis = .vertical
		labels.alignment = .leading
		labels.spacing = 4
		for view in [number, cover, labels] as [UIView] { row.addArrangedSubview(view) }
		row.spacing = 12
		row.alignment = .center
		row.isLayoutMarginsRelativeArrangement = true
		row.insetsLayoutMarginsFromSafeArea = false
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (cell: PlaylistDrawerCell, _) in
			cell.updateWrapping()
		}
		row.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(row)
		NSLayoutConstraint.activate([
			row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
			row.topAnchor.constraint(equalTo: contentView.topAnchor),
			row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
			number.widthAnchor.constraint(equalToConstant: 24),
			waveform.centerXAnchor.constraint(equalTo: number.centerXAnchor),
			waveform.centerYAnchor.constraint(equalTo: number.centerYAnchor),
			cover.widthAnchor.constraint(equalToConstant: 96),
			cover.heightAnchor.constraint(equalToConstant: 54),
			placeholder.centerXAnchor.constraint(equalTo: cover.centerXAnchor),
			placeholder.centerYAnchor.constraint(equalTo: cover.centerYAnchor),
			duration.trailingAnchor.constraint(equalTo: cover.trailingAnchor, constant: -4),
			duration.leadingAnchor.constraint(greaterThanOrEqualTo: cover.leadingAnchor, constant: 4),
			duration.bottomAnchor.constraint(equalTo: cover.bottomAnchor, constant: -4),
		])
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	private func updateWrapping() {
		let largeText = overlay && traitCollection.preferredContentSizeCategory.isAccessibilityCategory
		name.numberOfLines = largeText ? 0 : 2
		subtitle.numberOfLines = largeText ? 2 : 1
		part.numberOfLines = largeText ? 2 : 1
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		cover.resetCover()
		waveform.removeAllSymbolEffects()
	}

	func configure(queue: PlaybackQueueContext, index: Int, playing: Bool, overlay: Bool = false,
				   horizontalInset: CGFloat? = nil, roundedHighlight: Bool = false) {
		self.overlay = overlay
		self.roundedHighlight = roundedHighlight
		let hInset = horizontalInset ?? (overlay ? 16 : 14)
		self.horizontalInset = hInset
		selectionStyle = (overlay || roundedHighlight) ? .none : .default
		updateWrapping()
		row.directionalLayoutMargins = .init(
			top: overlay ? 10 : 8, leading: hInset,
			bottom: overlay ? 10 : 8, trailing: hInset
		)
		row.setCustomSpacing(overlay ? 6 : 10, after: number)
		waveform.tintColor = (overlay || roundedHighlight) ? .biliAccent : nil
		let item = queue.items[index]
		let active = index == queue.currentIndex
		number.text = "\(index + 1)"
		number.textColor = active ? .clear : .secondaryLabel
		waveform.isHidden = !active
		waveform.removeAllSymbolEffects()
		if active, playing, !UIAccessibility.isReduceMotionEnabled {
			waveform.addSymbolEffect(.variableColor.iterative, options: .repeating)
		}
		let source = item.coverURL ?? ""
		placeholder.isHidden = !source.isEmpty
		if source.isEmpty {
			cover.resetCover()
		} else {
			cover.setCover(request: UIKitCoverPipeline.request(
				urlString: source, drawnBox: CGSize(width: 96, height: 54),
				scale: UIKitCoverPipeline.resolvedDisplayScale(for: cover)
			))
		}
		let time = item.duration.flatMap { seconds -> String? in
			guard seconds > 0, let value = Int(exactly: seconds.rounded(.down)) else { return nil }
			return FormatUtils.duration(value)
		}
		duration.text = time.map { " \($0) " }
		duration.isHidden = time == nil
		var inlinePart = item.partBadge == nil ? nil : item.partTitle
		switch queue.kind {
		case .bangumiSeason where !item.artist.isEmpty:
			name.text = item.artist
			subtitle.text = item.title
		case .videoParts where item.partTitle?.isEmpty == false:
			name.text = item.partTitle
			subtitle.text = item.title
			inlinePart = nil
		default:
			name.text = item.title
			subtitle.text = item.artist
		}
		name.font = UIKitFeedFont.font(for: .libraryRowTitle, weight: active ? .semibold : .medium, traitCollection: traitCollection)
		subtitle.isHidden = subtitle.text?.isEmpty != false
		partRow.isHidden = item.partBadge == nil
		badge.text = item.partBadge.map { "  \($0)  " }
		part.text = inlinePart
		part.isHidden = inlinePart?.isEmpty != false
		accessibilityLabel = [name.text, item.partBadge, inlinePart, subtitle.text, time]
			.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
		accessibilityTraits = active ? [.button, .selected] : .button
		updateColors(active: active)
	}

	override func tintColorDidChange() {
		super.tintColorDidChange()
		updateColors(active: !waveform.isHidden)
	}

	override func setHighlighted(_ highlighted: Bool, animated: Bool) {
		super.setHighlighted(highlighted, animated: animated)
		guard overlay || roundedHighlight else { return }
		let apply = { self.row.alpha = highlighted ? 0.65 : 1 }
		if animated && !UIAccessibility.isReduceMotionEnabled {
			UIView.animate(withDuration: 0.14, animations: apply)
		} else {
			apply()
		}
	}

	private func updateColors(active: Bool) {
		let useRounded = overlay || roundedHighlight
		let accent: UIColor = useRounded ? .biliAccent : tintColor
		name.textColor = active ? accent : .label
		badge.textColor = active ? accent : .secondaryLabel
		badge.backgroundColor = active ? accent.withAlphaComponent(0.15) : .tertiarySystemFill
		guard !preservesExternalBackground else { return }
		if useRounded {
			var background = UIBackgroundConfiguration.clear()
			let inset = max(8, horizontalInset - 8)
			background.backgroundInsets = .init(top: 2, leading: inset, bottom: 2, trailing: inset)
			background.cornerRadius = 12
			let activeFill: UIColor = overlay
				? UIColor.white.withAlphaComponent(0.10)
				: UIColor.label.withAlphaComponent(0.06)
			background.backgroundColor = active ? activeFill : .clear
			backgroundConfiguration = background
		} else {
			backgroundConfiguration = nil
			backgroundColor = active ? UIColor.label.withAlphaComponent(0.06) : .clear
		}
	}
}

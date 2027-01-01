import Observation
import UIKit

extension PlayerViewModel {
	/// Swaps the render pool for an archived day (or back to live when `elements` is nil).
	func applyHistoryDanmaku(_ elements: [DanmakuElem]?, date: String?) {
		guard let store = danmakuStore else { return }
		store.applyHistory(elements, date: date)
		danmakuRealignPending = true
		noteDanmakuClock(displayTime)
	}
}

@MainActor
final class DanmakuListController: UITableViewController, UISearchResultsUpdating, UISearchBarDelegate {
	private let player: PlayerViewModel
	private let model: DanmakuListModel
	private let overlay: Bool
	private let search = UISearchController(searchResultsController: nil)
	private var overlaySearchBar: UISearchBar?
	private var overlayTitleLabel: UILabel?
	private var overlayOptionsButton: UIButton?
	private let rowsBinder = ObservationBinder<RowsSnapshot>()
	private let clockBinder = ObservationBinder<Int>()
	private var rows: [DanmakuElem] = []
	private var followsPlayback = true
	private var activeIndex: Int?
	private var closed = false
	private var userScrolling = false
	private var followTask: Task<Void, Never>?
	private var lastAutoScrollAt: CFTimeInterval = 0
	private nonisolated(unsafe) var lifecycleTokens: [NSObjectProtocol] = []
	var onClose: (() -> Void)?

	private struct RowsSnapshot: Equatable {
		let rowsRevision: UInt64
		let totalCount: Int
		let phase: DanmakuListModel.Phase
		let historyDate: String?
		let loadingHistory: Bool
		let loadingMore: Bool
		let filtering: Bool
		let query: String
		let showsBlocked: Bool
	}

	init(player: PlayerViewModel, overlay: Bool, model: DanmakuListModel? = nil) {
		self.player = player
		self.overlay = overlay
		self.model = model ?? DanmakuListModel(player: player)
		super.init(style: .plain)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	var listModel: DanmakuListModel { model }

	override func viewDidLoad() {
		super.viewDidLoad()
		title = String(localized: "Danmaku List")
		navigationItem.largeTitleDisplayMode = .never
		tableView.backgroundColor = overlay ? .clear : UINavigationController.readingSheetBackgroundColor
		tableView.rowHeight = UITableView.automaticDimension
		tableView.estimatedRowHeight = 52
		tableView.keyboardDismissMode = .onDrag
		tableView.register(DanmakuListCell.self, forCellReuseIdentifier: DanmakuListCell.reuseIdentifier)
		tableView.accessibilityIdentifier = "danmaku.list"
		if overlay {
			overrideUserInterfaceStyle = .dark
		} else {
			search.obscuresBackgroundDuringPresentation = false
			search.hidesNavigationBarDuringPresentation = false
			search.searchBar.placeholder = String(localized: "Search danmaku")
			search.searchResultsUpdater = self
			navigationItem.searchController = search
			navigationItem.preferredSearchBarPlacement = .stacked
			navigationItem.hidesSearchBarWhenScrolling = false
			navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.close() })
			navigationItem.rightBarButtonItem = optionsItem()
		}
		rowsBinder.start(derive: { [model] in
			RowsSnapshot(rowsRevision: model.rowsRevision, totalCount: model.totalCount, phase: model.phase,
						 historyDate: model.historyDate, loadingHistory: model.isLoadingHistory,
						 loadingMore: model.isLoadingMore, filtering: model.filtering, query: model.query,
						 showsBlocked: model.showsBlocked)
		}, apply: { [weak self] snapshot, previous in
			self?.apply(snapshot, previous: previous)
		})
		clockBinder.start(derive: { [player] in Int(player.displayTime.isFinite ? player.displayTime : 0) },
						  apply: { [weak self] second, _ in self?.follow(TimeInterval(second)) })
		let nc = NotificationCenter.default
		lifecycleTokens = [
			nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
				MainActor.assumeIsolated {
					self?.rowsBinder.suspend()
					self?.clockBinder.suspend()
				}
			},
			nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
				MainActor.assumeIsolated {
					guard let self, !self.closed, self.viewIfLoaded?.window != nil else { return }
					self.rowsBinder.resume()
					self.clockBinder.resume()
				}
			},
		]
		model.load(near: player.displayTime)
	}

	deinit {
		for token in lifecycleTokens {
			NotificationCenter.default.removeObserver(token)
		}
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		guard !closed else { return }
		rowsBinder.resume()
		clockBinder.resume()
	}

	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
		rowsBinder.suspend()
		clockBinder.suspend()
	}

	func makeOverlayHeader() -> UIStackView {
		let options = UIButton(type: .system)
		options.tintColor = .white
		options.showsMenuAsPrimaryAction = true
		options.accessibilityLabel = String(localized: "Danmaku List Options")
		options.translatesAutoresizingMaskIntoConstraints = false
		NSLayoutConstraint.activate([
			options.widthAnchor.constraint(equalToConstant: NavigationButtonStyle.hitSize),
			options.heightAnchor.constraint(equalToConstant: NavigationButtonStyle.hitSize),
		])
		overlayOptionsButton = options
		let header = PlayerDrawerNavigation.makeOverlayHeader(
			title: title ?? String(localized: "Danmaku List"),
			trailing: [options],
			showsDivider: false,
			onClose: { [weak self] in self?.close() }
		)
		header.container.directionalLayoutMargins = .init(top: 10, leading: 16, bottom: 4, trailing: 16)
		overlayTitleLabel = header.titleLabel

		let bar = UISearchBar()
		bar.searchBarStyle = .minimal
		bar.overrideUserInterfaceStyle = .dark
		bar.placeholder = String(localized: "Search danmaku")
		bar.delegate = self
		bar.directionalLayoutMargins = .init(top: 0, leading: 8, bottom: 0, trailing: 8)
		bar.searchTextField.backgroundColor = UIColor.white.withAlphaComponent(0.10)
		overlaySearchBar = bar

		let divider = UIView()
		divider.backgroundColor = .white.withAlphaComponent(0.12)
		AppDivider.constraint(for: divider).isActive = true

		let container = UIStackView(arrangedSubviews: [header.container, bar, divider])
		container.axis = .vertical
		container.spacing = 4
		container.setCustomSpacing(6, after: bar)
		syncOverlayHeaderControls()
		return container
	}

	private func syncOverlayHeaderControls() {
		overlayTitleLabel?.text = title
		guard let overlayOptionsButton else { return }
		let item = optionsItem()
		overlayOptionsButton.setImage(item.image, for: .normal)
		overlayOptionsButton.menu = item.menu
	}

	func detach() {
		closed = true
		followTask?.cancel()
		onClose = nil
		for token in lifecycleTokens {
			NotificationCenter.default.removeObserver(token)
		}
		lifecycleTokens.removeAll()
		rowsBinder.stop()
		clockBinder.stop()
		model.cancel()
		search.searchResultsUpdater = nil
		if search.isActive { search.isActive = false }
		overlaySearchBar?.delegate = nil
	}

	private func close() {
		guard !closed else { return }
		let action = onClose
		detach()
		action?()
	}

	func updateSearchResults(for searchController: UISearchController) {
		guard !closed, searchController.searchBar.searchTextField.markedTextRange == nil else { return }
		model.query = searchController.searchBar.text ?? ""
	}

	func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
		guard !closed, searchBar.searchTextField.markedTextRange == nil else { return }
		model.query = searchText
	}

	func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
		searchBar.resignFirstResponder()
	}

	// MARK: - Rendering

	private var pendingRowsReload = false

	private func apply(_ snapshot: RowsSnapshot, previous: RowsSnapshot?) {
		if previous == nil || snapshot.rowsRevision != previous?.rowsRevision {
			if previous != nil, tableView.isDragging || tableView.isDecelerating {
				pendingRowsReload = true
			} else {
				pendingRowsReload = false
				reloadRowsPreservingAnchorIfScrolled()
			}
		}
		if snapshot.historyDate != previous?.historyDate || snapshot.loadingHistory != previous?.loadingHistory
			|| snapshot.showsBlocked != previous?.showsBlocked {
			if !overlay {
				navigationItem.rightBarButtonItem = optionsItem()
			}
		}
		let count = snapshot.totalCount
		if let date = snapshot.historyDate {
			navigationItem.prompt = nil
			title = String(localized: "History \(date)")
		} else {
			title = count > 0 ? String(localized: "Danmaku List (\(count))") : String(localized: "Danmaku List")
		}
		if overlay { syncOverlayHeaderControls() }
		updateFeedback(snapshot)
	}

	private func updateFeedback(_ snapshot: RowsSnapshot) {
		guard rows.isEmpty else {
			contentUnavailableConfiguration = nil
			return
		}
		if snapshot.filtering || snapshot.loadingMore {
			contentUnavailableConfiguration = UIContentUnavailableConfiguration.loading()
			return
		}
		switch snapshot.phase {
		case .loading(let loaded, let total):
			var loading = UIContentUnavailableConfiguration.loading()
			loading.text = String(localized: "Loading danmaku…")
			loading.secondaryText = total > 1 ? "\(loaded)/\(total)" : nil
			contentUnavailableConfiguration = loading
		case .failed:
			var failure = UIContentUnavailableConfiguration.empty()
			failure.image = UIImage(systemName: "exclamationmark.triangle")
			failure.text = String(localized: "Failed to Load")
			failure.button = .filled()
			failure.button.title = String(localized: "Retry")
			failure.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.model.retry() }
			contentUnavailableConfiguration = failure
		case .unavailable:
			var empty = UIContentUnavailableConfiguration.empty()
			empty.image = UIImage(systemName: "text.bubble")
			empty.text = String(localized: "Danmaku unavailable for this video")
			contentUnavailableConfiguration = empty
		case .ready:
			if snapshot.query.isEmpty {
				var empty = UIContentUnavailableConfiguration.empty()
				empty.image = UIImage(systemName: "text.bubble")
				empty.text = String(localized: "No danmaku")
				contentUnavailableConfiguration = empty
			} else {
				var state = UIContentUnavailableConfigurationState(traitCollection: traitCollection)
				state.searchText = snapshot.query
				contentUnavailableConfiguration = UIContentUnavailableConfiguration.search().updated(for: state)
			}
		}
	}

	private func optionsItem() -> UIBarButtonItem {
		var children: [UIMenuElement] = [
			UIAction(title: String(localized: "Follow Playback"), image: UIImage(systemName: "arrow.down.to.line"),
					 state: followsPlayback ? .on : .off) { [weak self] _ in
				guard let self else { return }
				followsPlayback.toggle()
				if overlay {
					syncOverlayHeaderControls()
				} else {
					navigationItem.rightBarButtonItem = optionsItem()
				}
				if followsPlayback { follow(player.displayTime) }
			},
			UIAction(title: String(localized: "Show Blocked Danmaku"), image: UIImage(systemName: "eye.slash"),
					 state: model.showsBlocked ? .on : .off) { [weak self] _ in
				self?.model.showsBlocked.toggle()
			},
		]
		if model.canBrowseHistory {
			var history: [UIMenuElement] = [
				UIAction(title: String(localized: "History Danmaku…"), image: UIImage(systemName: "calendar"),
						 attributes: model.isLoadingHistory ? .disabled : []) { [weak self] _ in
					self?.presentHistoryPicker()
				},
			]
			if model.historyDate != nil {
				history.append(UIAction(title: String(localized: "Back to Live Danmaku"),
										image: UIImage(systemName: "dot.radiowaves.left.and.right")) { [weak self] _ in
					self?.model.selectHistory(date: nil)
				})
			}
			children.append(UIMenu(options: .displayInline, children: history))
		}
		let item = UIBarButtonItem(image: UIImage(systemName: model.historyDate == nil ? "ellipsis.circle" : "calendar.circle.fill"),
								   menu: UIMenu(children: children))
		item.accessibilityLabel = String(localized: "Danmaku List Options")
		return item
	}

	private func presentHistoryPicker() {
		guard !closed, presentedViewController == nil else { return }
		let picker = DanmakuHistoryPickerController(model: model) { [weak self] date in
			self?.model.selectHistory(date: date)
		}
		let nav = UINavigationController(rootViewController: picker)
		nav.modalPresentationStyle = .formSheet
		nav.overrideUserInterfaceStyle = overlay ? .dark : .unspecified
		nav.configureReadingSheet()
		if let sheet = nav.sheetPresentationController {
			sheet.detents = [.medium(), .large()]
			sheet.prefersGrabberVisible = true
		}
		present(nav, animated: true)
	}

	// MARK: - Follow playback

	private func follow(_ time: TimeInterval, animated: Bool = true) {
		guard !closed else { return }
		if model.historyDate == nil {
			model.loadWindow(near: time)
		}
		guard let index = model.rowIndex(at: time), rows.indices.contains(index) else { return }
		let previous = activeIndex
		guard previous != index else { return }
		activeIndex = index
		for path in [previous, index].compactMap({ $0 }).map({ IndexPath(row: $0, section: 0) }) {
			guard let cell = tableView.cellForRow(at: path) as? DanmakuListCell else { continue }
			cell.setActive(path.row == index)
		}
		guard followsPlayback, !userScrolling, !search.isActive,
			  overlaySearchBar?.isFirstResponder != true, index < rows.count else { return }
		let target = IndexPath(row: index, section: 0)
		let now = CACurrentMediaTime()
		let farJump: Bool
		if let visibleRows = tableView.indexPathsForVisibleRows, let first = visibleRows.first?.row, let last = visibleRows.last?.row {
			farJump = index < first - 20 || index > last + 20
		} else {
			farJump = false
		}
		if animated {
			if tableView.cellForRow(at: target) != nil {
				let visible = tableView.bounds.insetBy(dx: 0, dy: tableView.bounds.height * 0.2)
				if visible.contains(tableView.rectForRow(at: target)) { return }
			}
			let cooldown: TimeInterval = ProcessInfo.processInfo.isLowPowerModeEnabled ? 3.0 : 1.5
			if !farJump, now - lastAutoScrollAt < cooldown { return }
		}
		lastAutoScrollAt = now
		tableView.scrollToRow(at: target, at: .middle,
							  animated: animated && !farJump && !UIAccessibility.isReduceMotionEnabled)
	}

	override func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
		followTask?.cancel()
		userScrolling = true
	}

	override func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
		if !decelerate {
			flushPendingRowsReloadIfNeeded()
			resumeFollowingLater()
		}
	}

	override func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
		flushPendingRowsReloadIfNeeded()
		resumeFollowingLater()
	}

	private func flushPendingRowsReloadIfNeeded() {
		guard pendingRowsReload, !tableView.isDragging, !tableView.isDecelerating else { return }
		pendingRowsReload = false
		reloadRowsPreservingAnchorIfScrolled()
	}

	private func reloadRowsPreservingAnchorIfScrolled() {
		let anchor: (id: Int64, offsetY: CGFloat)? = {
			guard userScrolling, !rows.isEmpty,
				  let topPath = tableView.indexPathsForVisibleRows?.first,
				  rows.indices.contains(topPath.row) else { return nil }
			let rect = tableView.rectForRow(at: topPath)
			return (rows[topPath.row].id, rect.minY - tableView.contentOffset.y)
		}()
		rows = model.rows
		activeIndex = nil
		UIView.performWithoutAnimation {
			tableView.reloadData()
			if let anchor, let newRow = rows.firstIndex(where: { $0.id == anchor.id }) {
				tableView.layoutIfNeeded()
				let rect = tableView.rectForRow(at: IndexPath(row: newRow, section: 0))
				let y = max(-tableView.adjustedContentInset.top, rect.minY - anchor.offsetY)
				tableView.setContentOffset(CGPoint(x: 0, y: y), animated: false)
			}
		}
		follow(player.displayTime, animated: false)
	}

	private func resumeFollowingLater() {
		followTask?.cancel()
		followTask = Task { @MainActor [weak self] in
			do { try await Task.sleep(for: .seconds(3)) } catch { return }
			self?.userScrolling = false
		}
	}

	// MARK: - Table

	override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		rows.count
	}

	override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
		let cell = tableView.dequeueReusableCell(withIdentifier: DanmakuListCell.reuseIdentifier, for: indexPath)
		if let cell = cell as? DanmakuListCell, rows.indices.contains(indexPath.row) {
			let elem = rows[indexPath.row]
			cell.configure(elem, overlay: overlay, blocked: model.showsBlocked && model.isBlocked(elem))
			cell.setActive(indexPath.row == activeIndex)
		}
		return cell
	}

	override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
		guard !closed, !model.isFullPoolLoaded, model.historyDate == nil, !rows.isEmpty else { return }
		if indexPath.row <= 3 {
			model.loadAdjacentWindow(before: true)
		} else if indexPath.row >= rows.count - 4 {
			model.loadAdjacentWindow(before: false)
		}
	}

	override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
		tableView.deselectRow(at: indexPath, animated: true)
		guard !closed, rows.indices.contains(indexPath.row), player.mode.isSeekable else { return }
		UIImpactFeedbackGenerator(style: .light).impactOccurred()
		player.seek(to: rows[indexPath.row].progress)
		if !player.isPlaying { player.play() }
	}

	override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
		-> UISwipeActionsConfiguration? {
		guard rows.indices.contains(indexPath.row) else { return nil }
		let elem = rows[indexPath.row]
		var actions: [UIContextualAction] = []
		if !elem.midHash.isEmpty, !elem.isSelfSent {
			let block = UIContextualAction(style: .destructive, title: String(localized: "Block Sender")) { [weak self] _, _, done in
				self?.blockSender(elem)
				done(true)
			}
			block.image = UIImage(systemName: "person.slash")
			actions.append(block)
		}
		return UISwipeActionsConfiguration(actions: actions)
	}

	override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
							point: CGPoint) -> UIContextMenuConfiguration? {
		guard rows.indices.contains(indexPath.row) else { return nil }
		let elem = rows[indexPath.row]
		return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
			self?.menu(for: elem)
		}
	}

	private func menu(for elem: DanmakuElem) -> UIMenu {
		var items: [UIMenuElement] = [
			UIAction(title: String(localized: "Copy"), image: UIImage(systemName: "doc.on.doc")) { _ in
				UIPasteboard.general.string = elem.listText
			},
			UIAction(title: String(localized: "Jump to Time"), image: UIImage(systemName: "play")) { [weak self] _ in
				self?.player.seek(to: elem.progress)
			},
		]
		let serverBacked = DanmakuTapCoordinator.hasValidServerDanmakuID(elem) && player.mode == .vod
		if serverBacked, AuthManager.shared.isLoggedIn, let cid = model.source?.oid, let dmid = elem.identityKey {
			items.append(UIAction(title: String(localized: "Like"), image: UIImage(systemName: "hand.thumbsup")) { _ in
				Task {
					do {
						try await DanmakuAPI.likeDanmaku(cid: cid, dmid: dmid, like: true)
						AppNoticeCenter.shared.show(String(localized: "Liked +1"), style: .success)
					} catch {
						AppNoticeCenter.shared.showError(error.localizedDescription)
					}
				}
			})
		}
		var blocks: [UIMenuElement] = [
			UIAction(title: String(localized: "Block This Text"), image: UIImage(systemName: "text.badge.xmark"),
					 attributes: .destructive) { [weak self] _ in
				guard DanmakuTapCoordinator.shared.blockText(elem.listText) else { return }
				self?.model.rebuild()
				AppNoticeCenter.shared.show(String(localized: "Danmaku text blocked"), style: .success)
			},
		]
		if !elem.midHash.isEmpty, !elem.isSelfSent {
			blocks.append(UIAction(title: String(localized: "Block Sender"), image: UIImage(systemName: "person.slash"),
								   attributes: .destructive) { [weak self] _ in
				self?.blockSender(elem)
			})
		}
		items.append(UIMenu(options: .displayInline, children: blocks))
		if serverBacked, !elem.isSelfSent, AuthManager.shared.isLoggedIn, let cid = model.source?.oid,
		   let dmid = elem.identityKey {
			let reasons = DanmakuReportReason.allCases.map { reason in
				UIAction(title: reason.title) { _ in
					Task {
						do {
							try await DanmakuAPI.reportDanmaku(cid: cid, dmid: dmid, reason: reason.rawValue)
							AppNoticeCenter.shared.show(String(localized: "Report submitted"), style: .success)
						} catch {
							AppNoticeCenter.shared.showError(error.localizedDescription)
						}
					}
				}
			}
			items.append(UIMenu(title: String(localized: "Report"), image: UIImage(systemName: "flag"), children: reasons))
		}
		return UIMenu(children: items)
	}

	private func blockSender(_ elem: DanmakuElem) {
		DanmakuTapCoordinator.shared.blockSender(elem.midHash)
		model.rebuild()
		AppNoticeCenter.shared.show(String(localized: "Sender blocked"), style: .success)
	}
}

final class DanmakuListCell: UITableViewCell {
	static let reuseIdentifier = "DanmakuListCell"

	private let time = UILabel()
	private let swatch = UIView()
	private let kind = UILabel()
	private let message = UILabel()
	private let row = UIStackView()
	private let accentBar = UIView()

	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
		time.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .monospacedDigitSystemFont(ofSize: 12, weight: .medium))
		time.textColor = .secondaryLabel
		time.setContentHuggingPriority(.required, for: .horizontal)
		time.setContentCompressionResistancePriority(.required, for: .horizontal)
		swatch.layer.cornerRadius = 4
		swatch.layer.borderWidth = AppStroke.hairlineWidth
		kind.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 10, weight: .semibold))
		kind.textColor = .secondaryLabel
		kind.setContentHuggingPriority(.required, for: .horizontal)
		message.font = .preferredFont(forTextStyle: .subheadline)
		message.numberOfLines = 3
		for label in [time, kind, message] { label.adjustsFontForContentSizeCategory = true }
		row.axis = .horizontal
		row.alignment = .firstBaseline
		row.spacing = 10
		for view in [time, swatch, kind, message] as [UIView] { row.addArrangedSubview(view) }
		row.isLayoutMarginsRelativeArrangement = true
		row.directionalLayoutMargins = .init(top: 10, leading: 16, bottom: 10, trailing: 16)
		row.translatesAutoresizingMaskIntoConstraints = false
		accentBar.backgroundColor = .biliAccent
		accentBar.layer.cornerRadius = 1.5
		accentBar.isHidden = true
		accentBar.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(row)
		contentView.addSubview(accentBar)
		NSLayoutConstraint.activate([
			row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
			row.topAnchor.constraint(equalTo: contentView.topAnchor),
			row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
			swatch.widthAnchor.constraint(equalToConstant: 8),
			swatch.heightAnchor.constraint(equalToConstant: 8),
			accentBar.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 4),
			accentBar.widthAnchor.constraint(equalToConstant: 3),
			accentBar.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
			accentBar.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
		])
		registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: Self, _) in
			cell.swatch.layer.borderColor = UIColor.separator.resolvedColor(with: cell.traitCollection).cgColor
		}
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func configure(_ elem: DanmakuElem, overlay: Bool, blocked: Bool) {
		backgroundColor = .clear
		let text = elem.listText
		time.text = FormatUtils.duration(Int(elem.progress))
		message.text = text
		message.textColor = overlay ? .white : .label
		message.alpha = blocked ? 0.4 : 1
		let color = UIColor(rgb: elem.color)
		let isWhite = elem.color & 0xFF_FF_FF == 0xFF_FF_FF
		swatch.isHidden = isWhite
		swatch.backgroundColor = color
		swatch.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
		let badge: String? = switch elem.renderKind {
		case .top: String(localized: "Top")
		case .bottom: String(localized: "Bottom")
		case .advanced: String(localized: "Advanced")
		case .reverse: String(localized: "Reverse")
		case .scroll, .unsupported: nil
		}
		kind.text = elem.isSelfSent ? String(localized: "Mine") : badge
		kind.isHidden = kind.text == nil
		accessibilityLabel = [time.text, kind.text, text].compactMap { $0 }.joined(separator: ", ")
	}

	func setActive(_ active: Bool) {
		accentBar.isHidden = !active
		time.textColor = active ? .biliAccent : .secondaryLabel
	}
}

private extension UIColor {
	convenience init(rgb: UInt32) {
		self.init(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
				  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
	}
}

@MainActor
final class DanmakuHistoryPickerController: UIViewController, UICalendarViewDelegate, UICalendarSelectionSingleDateDelegate {
	private let model: DanmakuListModel
	private let onSelect: (String) -> Void
	private let calendarView = UICalendarView()
	private var available: Set<String> = []
	private var requestedMonths: Set<String> = []
	private static let dayFormatter: DateFormatter = {
		let formatter = DateFormatter()
		formatter.calendar = Calendar(identifier: .gregorian)
		formatter.locale = Locale(identifier: "en_US_POSIX")
		formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
		formatter.dateFormat = "yyyy-MM-dd"
		return formatter
	}()

	init(model: DanmakuListModel, onSelect: @escaping (String) -> Void) {
		self.model = model
		self.onSelect = onSelect
		super.init(nibName: nil, bundle: nil)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		title = String(localized: "History Danmaku")
		view.backgroundColor = UINavigationController.readingSheetBackgroundColor
		navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
			self?.dismiss(animated: true)
		})
		var calendar = Calendar(identifier: .gregorian)
		calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
		calendarView.calendar = calendar
		calendarView.locale = .current
		calendarView.tintColor = .biliAccent
		calendarView.availableDateRange = DateInterval(start: .distantPast, end: .now)
		calendarView.delegate = self
		calendarView.selectionBehavior = UICalendarSelectionSingleDate(delegate: self)
		calendarView.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(calendarView)
		NSLayoutConstraint.activate([
			calendarView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 8),
			calendarView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -8),
			calendarView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
			calendarView.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor),
		])
		loadMonth(containing: calendarView.visibleDateComponents)
	}

	private func loadMonth(containing components: DateComponents) {
		guard let year = components.year, let month = components.month else { return }
		let key = String(format: "%04d-%02d", year, month)
		guard requestedMonths.insert(key).inserted else { return }
		Task { @MainActor [weak self] in
			guard let self else { return }
			let dates = await model.availableDates(month: key)
			available.formUnion(dates)
			let reload = dates.compactMap { Self.dayFormatter.date(from: $0) }.map {
				calendarView.calendar.dateComponents([.year, .month, .day], from: $0)
			}
			if !reload.isEmpty { calendarView.reloadDecorations(forDateComponents: reload, animated: true) }
		}
	}

	private func key(for components: DateComponents?) -> String? {
		guard let year = components?.year, let month = components?.month, let day = components?.day else { return nil }
		return String(format: "%04d-%02d-%02d", year, month, day)
	}

	func calendarView(_ calendarView: UICalendarView, decorationFor dateComponents: DateComponents) -> UICalendarView.Decoration? {
		guard let key = key(for: dateComponents), available.contains(key) else { return nil }
		return .default(color: .biliAccent, size: .small)
	}

	func calendarView(_ calendarView: UICalendarView, didChangeVisibleDateComponentsFrom previousDateComponents: DateComponents) {
		loadMonth(containing: calendarView.visibleDateComponents)
	}

	func dateSelection(_ selection: UICalendarSelectionSingleDate, canSelectDate dateComponents: DateComponents?) -> Bool {
		key(for: dateComponents).map(available.contains) ?? false
	}

	func dateSelection(_ selection: UICalendarSelectionSingleDate, didSelectDate dateComponents: DateComponents?) {
		guard let key = key(for: dateComponents), available.contains(key) else { return }
		onSelect(key)
		dismiss(animated: true)
	}
}

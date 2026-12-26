import Kingfisher
import UIKit

// MARK: - ChatTableViewController

@MainActor
final class ChatTableViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
	private typealias RowModel = ChatMessageRow

	private struct RowSignature: Hashable {
		let id: Int
		let senderUid: Int?
		let msgType: Int?
		let msgStatus: Int?
		let content: String?
		let timestamp: Int?
		let previousTimestamp: Int?
	}

	private struct HeaderState: Equatable {
		let showHistoryFailure: Bool
		let failureMessage: String?
		let hasMore: Bool
		let isLoadingOlder: Bool
		let isReading: Bool
		let isRegularWidth: Bool
	}

	let tableView = UITableView(frame: .zero, style: .plain)
	private let headerContainer = ChatTableHeaderView()

	private var models: [RowModel] = []
	private var talkerID: Int = 0
	private var face: String?
	private var myUID: Int?
	private var bubbleMaxWidth: CGFloat = 260
	private var isRegularWidth: Bool = false

	private var onLoadOlder: (() -> Void)?
	private var onRetryHistory: (() -> Void)?
	private var onOpenUser: ((Int) -> Void)?
	private var onOpenURL: ((URL) -> Void)?
	private var onPreviewImage: ((URL) -> Void)?
	private var onRecall: ((SessionMsgsResult.ChatMessage) -> Void)?

	private var lastScrollTargetID: Int?
	private var pendingScrollTargetID: Int?
	private var hasPerformedInitialScroll = false
	private var isPinnedToBottom = true
	private var isProgrammaticScroll = false
	private var isAnimatingScrollToBottom = false
	private var lastRowSignatures: [RowSignature] = []
	private var lastRowsRevision: UInt64?
	private var lastRowsSeries: UUID?
	private var rowModelCache: [Int: (signature: RowSignature, model: RowModel)] = [:]
	private var measuredRowHeights: [Int: CGFloat] = [:] {
		didSet { if measuredRowHeights.isEmpty { estimatedRowHeights.removeAll(keepingCapacity: true) } }
	}
	private var estimatedRowHeights: [Int: CGFloat] = [:]
	private var measurementGeneration: UInt64 = 0
	private var lastHeaderState: HeaderState?
	private var lastLayoutWidth: CGFloat = 0
	private var lastBoundsHeight: CGFloat = 0
	private var lastAdjustedBottomInset: CGFloat = 0
	private typealias ReadingAnchor = MessageReadingAnchor<Int>
	private var widthChangeAnchor: ReadingAnchor?

	private var maxOffsetY: CGFloat {
		let insets = tableView.adjustedContentInset
		return max(-insets.top, tableView.contentSize.height + insets.bottom - tableView.bounds.height)
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .clear

		tableView.backgroundColor = .clear
		tableView.separatorStyle = .none
		tableView.allowsSelection = false
		tableView.keyboardDismissMode = .interactive
		tableView.rowHeight = UITableView.automaticDimension
		tableView.estimatedRowHeight = 76
		tableView.sectionHeaderTopPadding = 0
		tableView.contentInset = UIEdgeInsets(top: 12, left: 0, bottom: 12, right: 0)
		tableView.dataSource = self
		tableView.delegate = self
		tableView.translatesAutoresizingMaskIntoConstraints = false

		tableView.register(ChatMessageTableCell.self, forCellReuseIdentifier: ChatMessageTableCell.reuseIdentifier)
		tableView.register(ChatSystemNoticeTableCell.self, forCellReuseIdentifier: ChatSystemNoticeTableCell.reuseIdentifier)

		view.addSubview(tableView)
		NSLayoutConstraint.activate([
			tableView.topAnchor.constraint(equalTo: view.topAnchor),
			tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
		])

		registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: ChatTableViewController, _) in
			self.handleContentSizeCategoryChanged()
		}
	}

	override func viewSafeAreaInsetsDidChange() {
		super.viewSafeAreaInsetsDidChange()
		handleViewportHeightChangeIfNeeded()
	}

	override func viewWillLayoutSubviews() {
		super.viewWillLayoutSubviews()
		// The history can reflow between panes while its height stays unchanged.
		guard lastLayoutWidth > 0, view.bounds.width > 0, abs(view.bounds.width - lastLayoutWidth) > 0.5,
			  hasPerformedInitialScroll, !isPinnedToBottom, !tableView.isTracking else { return }
		widthChangeAnchor = captureReadingAnchor()
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		let width = tableView.bounds.width
		let anchor = widthChangeAnchor
		widthChangeAnchor = nil
		if width > 0, abs(width - lastLayoutWidth) > 0.5 {
			let hadWidth = lastLayoutWidth > 0
			lastLayoutWidth = width
			measuredRowHeights.removeAll(keepingCapacity: true)
			if hadWidth {
				measurementGeneration &+= 1
			}
			layoutTableHeaderIfNeeded()
			if hadWidth, hasPerformedInitialScroll, !tableView.isTracking, !models.isEmpty {
				lastBoundsHeight = tableView.bounds.height
				lastAdjustedBottomInset = tableView.adjustedContentInset.bottom
				if let anchor { restoreReadingAnchor(anchor) }
				else if isPinnedToBottom { scrollToBottom(animated: false) }
			}
		}
		if !hasPerformedInitialScroll, !models.isEmpty, tableView.bounds.height > 0 {
			hasPerformedInitialScroll = true
			lastScrollTargetID = pendingScrollTargetID
			lastBoundsHeight = tableView.bounds.height
			lastAdjustedBottomInset = tableView.adjustedContentInset.bottom
			scrollToBottom(animated: false)
			return
		}
		handleViewportHeightChangeIfNeeded()
	}

	private func captureReadingAnchor() -> ReadingAnchor? {
		ReadingAnchor(table: tableView, rows: models, id: \.row.id)
	}

	private func restoreReadingAnchor(_ anchor: ReadingAnchor) {
		isProgrammaticScroll = true
		anchor.restore(table: tableView, rows: models, id: \.row.id)
		isProgrammaticScroll = false
		isPinnedToBottom = (maxOffsetY - tableView.contentOffset.y) <= 36
	}

	private func handleContentSizeCategoryChanged() {
		measuredRowHeights.removeAll(keepingCapacity: true)
		measurementGeneration &+= 1
		if let state = lastHeaderState {
			applyHeaderState(state, shouldLayout: true)
		}
		let keepPinned = isPinnedToBottom
		UIView.performWithoutAnimation {
			tableView.reloadData()
			if hasPerformedInitialScroll, keepPinned, !models.isEmpty, tableView.bounds.height > 0 {
				scrollToBottom(animated: false)
			}
		}
	}

	private func handleViewportHeightChangeIfNeeded() {
		let currentBoundsHeight = tableView.bounds.height
		let currentBottomInset = tableView.adjustedContentInset.bottom
		guard currentBoundsHeight > 0 else { return }

		let hadPreviousMetrics = lastBoundsHeight > 0
		let previousVisibleBottom = lastBoundsHeight - lastAdjustedBottomInset
		let currentVisibleBottom = currentBoundsHeight - currentBottomInset
		let delta = previousVisibleBottom - currentVisibleBottom

		lastBoundsHeight = currentBoundsHeight
		lastAdjustedBottomInset = currentBottomInset

		guard hadPreviousMetrics, hasPerformedInitialScroll, !models.isEmpty else { return }
		guard abs(delta) > 0.5 else { return }

		if isPinnedToBottom {
			scrollToBottom(animated: false)
		} else if delta > 0 {
			let minOffsetY = -tableView.adjustedContentInset.top
			let targetY = min(maxOffsetY, max(minOffsetY, tableView.contentOffset.y + delta))
			isProgrammaticScroll = true
			tableView.setContentOffset(CGPoint(x: 0, y: targetY), animated: false)
			isProgrammaticScroll = false
		} else {
			let minOffsetY = -tableView.adjustedContentInset.top
			let clampedY = min(maxOffsetY, max(minOffsetY, tableView.contentOffset.y))
			if abs(clampedY - tableView.contentOffset.y) > 0.5 {
				isProgrammaticScroll = true
				tableView.setContentOffset(CGPoint(x: 0, y: clampedY), animated: false)
				isProgrammaticScroll = false
			}
		}
	}

	private func applyHeaderState(_ state: HeaderState, shouldLayout: Bool) {
		headerContainer.configure(
			showHistoryFailure: state.showHistoryFailure,
			failureMessage: state.failureMessage,
			hasMore: state.hasMore,
			isLoadingOlder: state.isLoadingOlder,
			isReading: state.isReading,
			isRegularWidth: state.isRegularWidth,
			onLoadOlder: { [weak self] in self?.onLoadOlder?() },
			onRetry: { [weak self] in self?.onRetryHistory?() }
		)
		if shouldLayout {
			layoutTableHeaderIfNeeded()
		}
	}

	func update(
		rows: [ChatViewModel.DisplayRow],
		rowsRevision: UInt64? = nil,
		rowsSeries: UUID? = nil,
		talkerID: Int,
		face: String?,
		myUID: Int?,
		bubbleMaxWidth: CGFloat,
		isRegularWidth: Bool,
		hasMore: Bool,
		isLoadingOlder: Bool,
		isReading: Bool,
		loadedOnce: Bool,
		historyFailure: String?,
		scrollTargetID: Int?,
		animateScroll: Bool,
		onLoadOlder: @escaping () -> Void,
		onRetryHistory: @escaping () -> Void,
		onOpenUser: @escaping (Int) -> Void,
		onOpenURL: @escaping (URL) -> Void,
		onPreviewImage: @escaping (URL) -> Void,
		onRecall: @escaping (SessionMsgsResult.ChatMessage) -> Void
	) {
		let oldTalkerID = self.talkerID
		let oldFace = self.face
		let oldMyUID = self.myUID
		let oldBubbleMaxWidth = self.bubbleMaxWidth
		let oldIsRegularWidth = self.isRegularWidth

		self.talkerID = talkerID
		self.face = face
		self.myUID = myUID
		self.bubbleMaxWidth = bubbleMaxWidth
		self.isRegularWidth = isRegularWidth
		self.pendingScrollTargetID = scrollTargetID
		self.onLoadOlder = onLoadOlder
		self.onRetryHistory = onRetryHistory
		self.onOpenUser = onOpenUser
		self.onOpenURL = onOpenURL
		self.onPreviewImage = onPreviewImage
		self.onRecall = onRecall

		let talkerChanged = oldTalkerID != talkerID
		if talkerChanged {
			hasPerformedInitialScroll = false
			isPinnedToBottom = true
			isAnimatingScrollToBottom = false
			lastScrollTargetID = nil
			lastRowsRevision = nil
			rowModelCache.removeAll(keepingCapacity: true)
			measuredRowHeights.removeAll(keepingCapacity: true)
			measurementGeneration &+= 1
		}

		let styleChanged = oldBubbleMaxWidth != bubbleMaxWidth || oldIsRegularWidth != isRegularWidth
		if styleChanged || oldMyUID != myUID {
			measuredRowHeights.removeAll(keepingCapacity: true)
			measurementGeneration &+= 1
		}
		let uidChanged = oldMyUID != myUID
		let faceChanged = oldFace != face

		let sameSeries = rowsSeries == lastRowsSeries
		lastRowsSeries = rowsSeries
		let appended = sameSeries && rowsSeries != nil && !talkerChanged && !models.isEmpty
			&& rows.count > models.count && models.count == lastRowSignatures.count
		let oldSignatures = appended ? [] : lastRowSignatures
		let newSignatures: [RowSignature]
		let rowsChanged: Bool
		if !talkerChanged, sameSeries,
		   let incomingRev = rowsRevision,
		   let currentRev = lastRowsRevision,
		   incomingRev == currentRev {
			newSignatures = oldSignatures
			rowsChanged = false
		} else {
			let built = rows.dropFirst(appended ? models.count : 0).map { row in
				RowSignature(
					id: row.id,
					senderUid: row.message.senderUid,
					msgType: row.message.msgType,
					msgStatus: row.message.msgStatus,
					content: row.message.content,
					timestamp: row.message.timestamp,
					previousTimestamp: row.previousTimestamp
				)
			}
			if appended { lastRowSignatures.append(contentsOf: built) }
			newSignatures = appended ? lastRowSignatures : built
			rowsChanged = appended || built != oldSignatures
		}
		lastRowsRevision = rowsRevision

		let headerState = HeaderState(
			showHistoryFailure: !rows.isEmpty && loadedOnce && historyFailure != nil,
			failureMessage: historyFailure,
			hasMore: hasMore,
			isLoadingOlder: isLoadingOlder,
			isReading: hasMore && !isLoadingOlder ? isReading : false,
			isRegularWidth: isRegularWidth
		)
		let headerChanged = headerState != lastHeaderState
		lastHeaderState = headerState

		// Capture prepend anchor BEFORE mutating tableHeaderView so header height delta is accounted for.
		let previousFirstID = models.first?.row.id
		let isPrepend = rowsChanged
			&& !styleChanged
			&& !talkerChanged
			&& !uidChanged
			&& previousFirstID != nil
			&& rows.first?.id != previousFirstID
			&& rows.contains(where: { $0.id == previousFirstID })

		let preservedAnchor = isPrepend || (styleChanged && !talkerChanged && !uidChanged && !isPinnedToBottom)
			? captureReadingAnchor() : nil

		if !isPrepend, headerChanged {
			applyHeaderState(headerState, shouldLayout: true)
		}

		if !rowsChanged && !styleChanged && !talkerChanged && !uidChanged && faceChanged {
			if let visible = tableView.indexPathsForVisibleRows, !visible.isEmpty {
				tableView.reconfigureRows(at: visible)
			}
		} else if rowsChanged || styleChanged || talkerChanged || uidChanged || faceChanged {
			let oldCount = models.count
			let previousModels = appended ? [] : models
			let newModels: [RowModel]
			if appended {
				for index in models.count..<rows.count {
					let row = rows[index]
					let model = RowModel(row)
					rowModelCache[row.id] = (newSignatures[index], model)
					models.append(model)
				}
				newModels = models
			} else if rowsChanged {
				var nextCache: [Int: (signature: RowSignature, model: RowModel)] = [:]
				nextCache.reserveCapacity(rows.count)
				var builtModels: [RowModel] = []
				builtModels.reserveCapacity(rows.count)
				for (index, row) in rows.enumerated() {
					let signature = newSignatures[index]
					if let cached = rowModelCache[row.id], cached.signature == signature {
						let reused = RowModel(row, reusing: cached.model)
						nextCache[row.id] = (signature, reused)
						builtModels.append(reused)
					} else {
						measuredRowHeights.removeValue(forKey: row.id)
						estimatedRowHeights.removeValue(forKey: row.id)
						let model = RowModel(row)
						nextCache[row.id] = (signature, model)
						builtModels.append(model)
					}
				}
				rowModelCache = nextCache
				newModels = builtModels
			} else {
				newModels = previousModels
			}

			let canIncrementalUpdate = hasPerformedInitialScroll
				&& !styleChanged
				&& !talkerChanged
				&& !uidChanged
				&& !faceChanged
				&& oldCount > 0
				&& !newModels.isEmpty
				&& tableView.numberOfRows(inSection: 0) == oldCount

			let isAppend = canIncrementalUpdate
				&& newModels.count > oldCount
				&& (appended || zip(previousModels, newModels).allSatisfy { $0.row.id == $1.row.id })

			let isInPlaceUpdate = canIncrementalUpdate
				&& newModels.count == oldCount
				&& zip(previousModels, newModels).allSatisfy { $0.row.id == $1.row.id }

			models = newModels
			lastRowSignatures = newSignatures

			if isAppend {
				let insertedPaths = (oldCount..<newModels.count).map { IndexPath(row: $0, section: 0) }
				var changedPrefixReconfigure: [IndexPath] = []
				var changedPrefixReload: [IndexPath] = []
				for idx in previousModels.indices where oldSignatures[idx] != newSignatures[idx] {
					let path = IndexPath(row: idx, section: 0)
					if previousModels[idx].isSystemNotice == newModels[idx].isSystemNotice {
						changedPrefixReconfigure.append(path)
					} else {
						changedPrefixReload.append(path)
					}
				}
				let wasPinned = isPinnedToBottom
				let applyUpdates = {
					self.tableView.performBatchUpdates {
						self.tableView.insertRows(
							at: insertedPaths,
							with: animateScroll ? .fade : .none
						)
						if !changedPrefixReconfigure.isEmpty {
							self.tableView.reconfigureRows(at: changedPrefixReconfigure)
						}
						if !changedPrefixReload.isEmpty {
							self.tableView.reloadRows(at: changedPrefixReload, with: .none)
						}
					}
				}
				if animateScroll {
					applyUpdates()
				} else {
					UIView.performWithoutAnimation(applyUpdates)
				}

				let targetsAppendedRow: Bool = {
					guard let scrollTargetID, scrollTargetID != lastScrollTargetID else { return false }
					return newModels[oldCount...].contains(where: { $0.row.id == scrollTargetID })
				}()
				if wasPinned || targetsAppendedRow {
					if targetsAppendedRow {
						lastScrollTargetID = scrollTargetID
					}
					scrollToBottom(animated: animateScroll)
				}
			} else if isInPlaceUpdate {
				var reconfigurePaths: [IndexPath] = []
				var reloadPaths: [IndexPath] = []
				for idx in 0..<newModels.count where oldSignatures[idx] != newSignatures[idx] {
					let path = IndexPath(row: idx, section: 0)
					if previousModels[idx].isSystemNotice == newModels[idx].isSystemNotice {
						reconfigurePaths.append(path)
					} else {
						reloadPaths.append(path)
					}
				}
				let wasPinned = isPinnedToBottom
				let applyUpdates = {
					self.tableView.performBatchUpdates {
						if !reconfigurePaths.isEmpty {
							self.tableView.reconfigureRows(at: reconfigurePaths)
						}
						if !reloadPaths.isEmpty {
							self.tableView.reloadRows(at: reloadPaths, with: animateScroll ? .fade : .none)
						}
					}
				}
				if animateScroll {
					applyUpdates()
				} else {
					UIView.performWithoutAnimation(applyUpdates)
				}
				if wasPinned {
					scrollToBottom(animated: false)
				}
			} else {
				let wasPinned = isPinnedToBottom
				UIView.performWithoutAnimation {
					if isPrepend, headerChanged {
						applyHeaderState(headerState, shouldLayout: true)
					}
					tableView.reloadData()
					if let anchor = preservedAnchor {
						restoreReadingAnchor(anchor)
					} else if !hasPerformedInitialScroll, !models.isEmpty, tableView.bounds.height > 0 {
						hasPerformedInitialScroll = true
						lastScrollTargetID = scrollTargetID
						lastBoundsHeight = tableView.bounds.height
						lastAdjustedBottomInset = tableView.adjustedContentInset.bottom
						scrollToBottom(animated: false)
					} else if hasPerformedInitialScroll, wasPinned, !models.isEmpty, tableView.bounds.height > 0 {
						scrollToBottom(animated: false)
					}
				}
			}
		}

		if hasPerformedInitialScroll {
			if let scrollTargetID, scrollTargetID != lastScrollTargetID {
				lastScrollTargetID = scrollTargetID
				if let index = models.firstIndex(where: { $0.row.id == scrollTargetID }),
				   tableView.numberOfRows(inSection: 0) > index
				{
					if index == models.count - 1 {
						scrollToBottom(animated: animateScroll)
					} else {
						isProgrammaticScroll = true
						tableView.scrollToRow(
							at: IndexPath(row: index, section: 0),
							at: .bottom,
							animated: animateScroll
						)
						isProgrammaticScroll = false
					}
				}
			} else if scrollTargetID == nil {
				lastScrollTargetID = nil
			}
		}
	}

	private func layoutTableHeaderIfNeeded() {
		let width = tableView.bounds.width
		guard width > 0 else { return }
		if !headerContainer.hasVisibleContent {
			if tableView.tableHeaderView != nil {
				tableView.tableHeaderView = nil
			}
			return
		}
		let targetSize = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
		let fitting = headerContainer.systemLayoutSizeFitting(
			targetSize,
			withHorizontalFittingPriority: .required,
			verticalFittingPriority: .fittingSizeLevel
		)
		let height = ceil(fitting.height)
		if tableView.tableHeaderView !== headerContainer || abs(headerContainer.frame.height - height) > 0.5 || abs(headerContainer.frame.width - width) > 0.5 {
			headerContainer.frame = CGRect(x: 0, y: 0, width: width, height: height)
			tableView.tableHeaderView = headerContainer
		}
	}

	private func scrollToBottom(animated: Bool) {
		guard !models.isEmpty, tableView.bounds.height > 0 else { return }
		isPinnedToBottom = true
		if animated {
			isProgrammaticScroll = true
			tableView.layoutIfNeeded()
			let targetY = maxOffsetY
			isAnimatingScrollToBottom = abs(targetY - tableView.contentOffset.y) > 0.5
			tableView.setContentOffset(CGPoint(x: 0, y: targetY), animated: true)
			isProgrammaticScroll = false
		} else {
			isAnimatingScrollToBottom = false
			isProgrammaticScroll = true
			UIView.performWithoutAnimation {
				let lastRow = models.count - 1
				if tableView.numberOfRows(inSection: 0) > lastRow {
					tableView.scrollToRow(
						at: IndexPath(row: lastRow, section: 0),
						at: .bottom,
						animated: false
					)
				}
				tableView.layoutIfNeeded()
				let targetY = maxOffsetY
				if abs(targetY - tableView.contentOffset.y) > 0.5 {
					tableView.setContentOffset(CGPoint(x: 0, y: targetY), animated: false)
				}
			}
			isProgrammaticScroll = false
		}
	}

	// MARK: - UIScrollViewDelegate

	func scrollViewDidScroll(_ scrollView: UIScrollView) {
		guard hasPerformedInitialScroll,
			  !models.isEmpty,
			  !isProgrammaticScroll,
			  !isAnimatingScrollToBottom,
			  scrollView.bounds.height > 0 else { return }
		guard abs(scrollView.bounds.width - lastLayoutWidth) <= 0.5,
			  abs(scrollView.bounds.height - lastBoundsHeight) <= 0.5,
			  abs(scrollView.adjustedContentInset.bottom - lastAdjustedBottomInset) <= 0.5 else { return }
		isPinnedToBottom = (maxOffsetY - scrollView.contentOffset.y) <= 36
	}

	func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
		isAnimatingScrollToBottom = false
	}

	func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
		isAnimatingScrollToBottom = false
		isPinnedToBottom = false
	}

	func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
		let wasAnimatingBottom = isAnimatingScrollToBottom
		isAnimatingScrollToBottom = false
		if wasAnimatingBottom, isPinnedToBottom, abs(maxOffsetY - scrollView.contentOffset.y) > 1 {
			scrollToBottom(animated: false)
		}
	}

	func scrollViewDidChangeAdjustedContentInset(_ scrollView: UIScrollView) {
		handleViewportHeightChangeIfNeeded()
	}

	// MARK: - UITableViewDataSource

	func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		models.count
	}

	func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
		guard indexPath.row < models.count else { return 76 }
		let model = models[indexPath.row]
		return measuredRowHeights[model.row.id] ?? estimatedHeight(for: model)
	}

	/// History that was never displayed still needs a height close to the real one.
	/// A flat guess makes the content size change on most rows scrolled into view.
	private func estimatedHeight(for model: RowModel) -> CGFloat {
		if let cached = estimatedRowHeights[model.row.id] { return cached }
		let width = tableView.bounds.width
		guard width > 0 else { return 76 }
		let bubble: CGFloat
		switch model.payload {
		case .text(let text):
			let mine = model.row.message.senderUid == myUID
			let column = min(width - 32, ReadableWidth.feed)
			let limit = min(bubbleMaxWidth, column - 48 - (mine ? 0 : 34 + AppSpacing.s)) - 26
			let font = UIKitFeedFont.font(for: .messageBody, traitCollection: traitCollection)
			let body = text.isEmpty ? String(localized: "[Unsupported message]") : text
			let bounds = (body as NSString).boundingRect(
				with: CGSize(width: max(1, limit), height: .greatestFiniteMagnitude),
				options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil
			)
			// UITableView aligns fitted rows to display pixels, not whole points.
			let scale = max(1, traitCollection.displayScale)
			bubble = max(34, ceil(bounds.height * scale) / scale + 18)
		case .image: bubble = 150
		case .sticker: bubble = 120
		case .recalled: bubble = 32
		case .card, .systemNotice: return 76
		}
		var height = 2 + AppSpacing.s + bubble
		if model.timestampChip != nil {
			let meta = UIKitFeedFont.font(for: .messageMeta, traitCollection: traitCollection)
			height += ceil(meta.lineHeight) + 2 * AppSpacing.xs + 12 + 4
		}
		estimatedRowHeights[model.row.id] = height
		return height
	}

	func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
		recordMeasuredHeight(for: cell)
	}

	func tableView(_ tableView: UITableView, didEndDisplaying cell: UITableViewCell, forRowAt indexPath: IndexPath) {
		recordMeasuredHeight(for: cell)
	}

	private func recordMeasuredHeight(for cell: UITableViewCell) {
		guard let measuredCell = cell as? ChatMeasuredHeightCell,
			  let rowID = measuredCell.displayedRowID,
			  measuredCell.displayedMeasurementGeneration == measurementGeneration,
			  cell.frame.height > 1 else { return }
		measuredRowHeights[rowID] = cell.frame.height
	}

	func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
		let model = models[indexPath.row]
		if case .systemNotice(let text, let urlString) = model.payload {
			guard let cell = tableView.dequeueReusableCell(
				withIdentifier: ChatSystemNoticeTableCell.reuseIdentifier,
				for: indexPath
			) as? ChatSystemNoticeTableCell else {
				return UITableViewCell()
			}
			cell.displayedRowID = model.row.id
			cell.displayedMeasurementGeneration = measurementGeneration
			cell.configure(
				timestampChip: model.timestampChip,
				text: text,
				actionURL: urlString.flatMap(URL.init(string:)),
				maxWidth: bubbleMaxWidth + 60,
				isRegularWidth: isRegularWidth,
				onOpenURL: { [weak self] url in self?.onOpenURL?(url) }
			)
			return cell
		}

		guard let cell = tableView.dequeueReusableCell(
			withIdentifier: ChatMessageTableCell.reuseIdentifier,
			for: indexPath
		) as? ChatMessageTableCell else {
			return UITableViewCell()
		}
		cell.displayedRowID = model.row.id
		cell.displayedMeasurementGeneration = measurementGeneration
		let message = model.row.message
		let isMine = message.senderUid == myUID
		let canRecall = ChatRecallPolicy.canRecall(message: message, myUID: myUID)
		cell.configure(
			timestampChip: model.timestampChip,
			payload: model.payload,
			isMine: isMine,
			face: face,
			bubbleMaxWidth: bubbleMaxWidth,
			isRegularWidth: isRegularWidth,
			canRecall: canRecall,
			onTapAvatar: { [weak self] in
				guard let self else { return }
				self.onOpenUser?(self.talkerID)
			},
			onOpenURL: { [weak self] url in self?.onOpenURL?(url) },
			onPreviewImage: model.previewURL.map { url in
				{ [weak self] in self?.onPreviewImage?(url) }
			},
			onRecall: { [weak self] in self?.onRecall?(message) }
		)
		return cell
	}
}

// MARK: - Table Header (Load Earlier / History Failure)

@MainActor
private final class ChatTableHeaderView: UIView {
	private let stack = UIStackView()
	private let failureStack = UIStackView()
	private let failureTitle = UILabel()
	private let failureDetail = UILabel()
	private let retryButton = UIButton(type: .system)

	private let loadEarlierButton = UIButton(type: .system)
	private let spinner = UIActivityIndicatorView(style: .medium)

	private var onLoadOlder: (() -> Void)?
	private var onRetry: (() -> Void)?
	private(set) var hasVisibleContent = false

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear

		failureTitle.text = String(localized: "Load Failed")
		failureTitle.font = UIKitFeedFont.systemFont(
			textStyle: .subheadline,
			weight: .semibold,
			traitCollection: traitCollection
		)
		failureTitle.textColor = .label
		failureTitle.textAlignment = .center

		failureDetail.font = UIKitFeedFont.systemFont(
			textStyle: .caption,
			traitCollection: traitCollection
		)
		failureDetail.textColor = .secondaryLabel
		failureDetail.textAlignment = .center
		failureDetail.numberOfLines = 0

		var retryConfig = UIButton.Configuration.filled()
		retryConfig.cornerStyle = .capsule
		retryConfig.baseBackgroundColor = .biliAccent
		retryConfig.baseForegroundColor = .white
		retryConfig.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20)
		let retryFont = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .semibold)
		retryConfig.attributedTitle = AttributedString(String(localized: "Retry"), attributes: AttributeContainer([.font: retryFont]))
		retryButton.configuration = retryConfig
		retryButton.addTarget(self, action: #selector(handleRetry), for: .touchUpInside)

		failureStack.axis = .vertical
		failureStack.alignment = .center
		failureStack.spacing = 6
		failureStack.addArrangedSubview(failureTitle)
		failureStack.addArrangedSubview(failureDetail)
		failureStack.addArrangedSubview(retryButton)

		loadEarlierButton.setTitle(String(localized: "Load earlier messages"), for: .normal)
		loadEarlierButton.setTitleColor(.secondaryLabel, for: .normal)
		loadEarlierButton.titleLabel?.font = UIKitFeedFont.font(
			for: .messageMeta,
			traitCollection: traitCollection
		)
		loadEarlierButton.addTarget(self, action: #selector(handleLoadOlder), for: .touchUpInside)

		spinner.hidesWhenStopped = true

		stack.axis = .vertical
		stack.alignment = .center
		stack.spacing = 8
		stack.addArrangedSubview(failureStack)
		stack.addArrangedSubview(loadEarlierButton)
		stack.addArrangedSubview(spinner)
		stack.translatesAutoresizingMaskIntoConstraints = false
		addSubview(stack)

		let loadEarlierMinHeight = loadEarlierButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
		loadEarlierMinHeight.priority = UILayoutPriority(999)
		let retryMinHeight = retryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
		retryMinHeight.priority = UILayoutPriority(999)

		NSLayoutConstraint.activate([
			stack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
			stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
			stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
			stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
			loadEarlierMinHeight,
			retryMinHeight,
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	func configure(
		showHistoryFailure: Bool,
		failureMessage: String?,
		hasMore: Bool,
		isLoadingOlder: Bool,
		isReading: Bool,
		isRegularWidth: Bool,
		onLoadOlder: @escaping () -> Void,
		onRetry: @escaping () -> Void
	) {
		self.onLoadOlder = onLoadOlder
		self.onRetry = onRetry

		failureTitle.font = UIKitFeedFont.systemFont(
			textStyle: .subheadline,
			weight: .semibold,
			traitCollection: traitCollection
		)
		failureDetail.font = UIKitFeedFont.systemFont(
			textStyle: .caption,
			traitCollection: traitCollection
		)
		failureStack.isHidden = !showHistoryFailure
		failureDetail.text = failureMessage
		failureDetail.isHidden = (failureMessage ?? "").isEmpty

		loadEarlierButton.titleLabel?.font = UIKitFeedFont.font(
			for: .messageMeta,
			traitCollection: traitCollection
		)

		if hasMore {
			if isLoadingOlder {
				loadEarlierButton.isHidden = true
				spinner.isHidden = false
				spinner.startAnimating()
			} else {
				loadEarlierButton.isHidden = false
				loadEarlierButton.isEnabled = !isReading
				spinner.stopAnimating()
				spinner.isHidden = true
			}
		} else {
			loadEarlierButton.isHidden = true
			spinner.stopAnimating()
			spinner.isHidden = true
		}

		hasVisibleContent = showHistoryFailure || hasMore
	}

	@objc private func handleLoadOlder() {
		onLoadOlder?()
	}

	@objc private func handleRetry() {
		onRetry?()
	}
}

// MARK: - Timestamp Chip View

@MainActor
private final class ChatTimestampChipView: UIView {
	private let label = UILabel()

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .tertiarySystemFill
		layer.cornerCurve = .continuous
		clipsToBounds = true

		label.textColor = .secondaryLabel
		label.textAlignment = .center
		label.translatesAutoresizingMaskIntoConstraints = false
		addSubview(label)

		NSLayoutConstraint.activate([
			label.topAnchor.constraint(equalTo: topAnchor, constant: AppSpacing.xs),
			label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -AppSpacing.xs),
			label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
			label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		layer.cornerRadius = bounds.height / 2
	}

	func configure(text: String, isRegularWidth: Bool) {
		label.font = UIKitFeedFont.font(
			for: .messageMeta,
			traitCollection: traitCollection
		)
		label.text = text
	}
}

// MARK: - Uneven Bubble Background View

@MainActor
private final class ChatBubbleSurfaceView: UIView {
	private let fillShape = CAShapeLayer()
	private let borderShape = CAShapeLayer()
	private var isMine: Bool = false
	private var lastColorKey: (isMine: Bool, style: UIUserInterfaceStyle)?
	private var lastLayoutBounds: CGRect = .zero
	private var lastLayoutIsMine: Bool?

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear
		layer.insertSublayer(fillShape, at: 0)
		borderShape.fillColor = UIColor.clear.cgColor
		borderShape.lineWidth = AppStroke.hairlineWidth
		layer.addSublayer(borderShape)
		registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
			self.updateColors(force: true)
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	func configure(isMine: Bool) {
		let changed = self.isMine != isMine
		self.isMine = isMine
		updateColors(force: false)
		if changed || lastLayoutIsMine != isMine {
			setNeedsLayout()
		}
	}

	private func updateColors(force: Bool) {
		let style = traitCollection.userInterfaceStyle
		if !force, let last = lastColorKey, last.isMine == isMine, last.style == style {
			return
		}
		lastColorKey = (isMine, style)

		CATransaction.begin()
		CATransaction.setDisableActions(true)
		if isMine {
			fillShape.fillColor = UIColor.biliAccent.resolvedColor(with: traitCollection).cgColor
			borderShape.isHidden = true
		} else {
			fillShape.fillColor = UIColor.secondarySystemBackground.resolvedColor(with: traitCollection).cgColor
			borderShape.isHidden = false
			let borderColor = style == .dark
				? UIColor.white.withAlphaComponent(0.08)
				: UIColor.label.withAlphaComponent(0.06)
			borderShape.strokeColor = borderColor.resolvedColor(with: traitCollection).cgColor
		}
		CATransaction.commit()
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		guard bounds != lastLayoutBounds || lastLayoutIsMine != isMine else { return }
		lastLayoutBounds = bounds
		lastLayoutIsMine = isMine

		let outerPath = Self.bubblePath(in: bounds, isMine: isMine).cgPath
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		fillShape.frame = bounds
		fillShape.path = outerPath
		if !isMine {
			borderShape.frame = bounds
			let insetRect = bounds.insetBy(dx: AppStroke.hairlineWidth / 2, dy: AppStroke.hairlineWidth / 2)
			borderShape.path = Self.bubblePath(in: insetRect, isMine: isMine).cgPath
		}
		CATransaction.commit()
	}

	private static func bubblePath(in rect: CGRect, isMine: Bool) -> UIBezierPath {
		guard rect.width > 0, rect.height > 0 else { return UIBezierPath(rect: rect) }
		let tl: CGFloat = 16
		let tr: CGFloat = 16
		let bl: CGFloat = isMine ? 16 : 5
		let br: CGFloat = isMine ? 5 : 16
		let maxR = min(rect.width, rect.height) / 2
		let rTL = min(tl, maxR)
		let rTR = min(tr, maxR)
		let rBL = min(bl, maxR)
		let rBR = min(br, maxR)

		let path = UIBezierPath()
		path.move(to: CGPoint(x: rect.minX + rTL, y: rect.minY))
		path.addLine(to: CGPoint(x: rect.maxX - rTR, y: rect.minY))
		path.addArc(
			withCenter: CGPoint(x: rect.maxX - rTR, y: rect.minY + rTR),
			radius: rTR,
			startAngle: -.pi / 2,
			endAngle: 0,
			clockwise: true
		)
		path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - rBR))
		path.addArc(
			withCenter: CGPoint(x: rect.maxX - rBR, y: rect.maxY - rBR),
			radius: rBR,
			startAngle: 0,
			endAngle: .pi / 2,
			clockwise: true
		)
		path.addLine(to: CGPoint(x: rect.minX + rBL, y: rect.maxY))
		path.addArc(
			withCenter: CGPoint(x: rect.minX + rBL, y: rect.maxY - rBL),
			radius: rBL,
			startAngle: .pi / 2,
			endAngle: .pi,
			clockwise: true
		)
		path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + rTL))
		path.addArc(
			withCenter: CGPoint(x: rect.minX + rTL, y: rect.minY + rTL),
			radius: rTL,
			startAngle: .pi,
			endAngle: -.pi / 2,
			clockwise: true
		)
		path.close()
		return path
	}
}

@MainActor
private protocol ChatMeasuredHeightCell: UITableViewCell {
	var displayedRowID: Int? { get set }
	var displayedMeasurementGeneration: UInt64 { get set }
}

// MARK: - Chat Message Bubble Cell

@MainActor
private final class ChatMessageTableCell: UITableViewCell, ChatMeasuredHeightCell, UIContextMenuInteractionDelegate {
	static let reuseIdentifier = "ChatMessageTableCell"

	var displayedRowID: Int?
	var displayedMeasurementGeneration: UInt64 = 0

	private let columnContainer = UIView()
	private let rootStack = UIStackView()
	private let timestampWrapper = UIView()
	private let timestampChip = ChatTimestampChipView()

	private let rowContainer = UIView()
	private let avatarView = UIImageView()
	private let avatarFallbackIcon = UIImageView()
	private let bubbleHost = UIView()

	private let textSurface = ChatBubbleSurfaceView()
	private let plainText = UILabel()
	private lazy var textView: UITextView = {
		let view = UITextView()
		view.backgroundColor = .clear
		view.isEditable = false
		view.isScrollEnabled = false
		view.isSelectable = false
		view.textContainerInset = .zero
		view.textContainer.lineFragmentPadding = 0
		view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTextTap(_:))))
		return view
	}()
	private weak var mountedText: UIView?

	private let recalledLabel = UILabel()

	private let mediaImageView = UIImageView()
	private var mediaWidthConstraint: NSLayoutConstraint!
	private var mediaHeightConstraint: NSLayoutConstraint!

	private enum BubbleContentKind {
		case text
		case recalled
		case media
		case card
	}

	private let cardView = ChatRichCardView()

	private var textConstraints: [NSLayoutConstraint] = []
	private var recalledConstraints: [NSLayoutConstraint] = []
	private var mediaConstraints: [NSLayoutConstraint] = []
	private var cardConstraints: [NSLayoutConstraint] = []
	private var activeBubbleKind: BubbleContentKind?

	private var bubbleMaxWidthConstraint: NSLayoutConstraint!
	private var bubbleLeadingToAvatar: NSLayoutConstraint!
	private var bubbleTrailingLimitForReceived: NSLayoutConstraint!
	private var bubbleLeadingToRow: NSLayoutConstraint!
	private var bubbleTrailingToRow: NSLayoutConstraint!
	private var appliedIsMine: Bool?

	private var activeAvatarRequest: UIKitCoverPipeline.CoverRequest?
	private var currentMediaURL: String?
	private var currentTextForCopy: String?
	private var canRecall = false
	private var onTapAvatar: (() -> Void)?
	private var onPreviewImage: (() -> Void)?
	private var onOpenURL: ((URL) -> Void)?
	private var onRecall: (() -> Void)?

	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		selectionStyle = .none

		columnContainer.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(columnContainer)

		let colLeading = columnContainer.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 16)
		colLeading.priority = UILayoutPriority(999)
		let colTrailing = columnContainer.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -16)
		colTrailing.priority = UILayoutPriority(999)
		let maxColWidth = columnContainer.widthAnchor.constraint(lessThanOrEqualToConstant: ReadableWidth.feed)
		maxColWidth.priority = UILayoutPriority(999)
		let fullWidth = columnContainer.widthAnchor.constraint(equalTo: contentView.widthAnchor, constant: -32)
		fullWidth.priority = .defaultHigh

		NSLayoutConstraint.activate([
			columnContainer.topAnchor.constraint(equalTo: contentView.topAnchor),
			columnContainer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
			columnContainer.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
			colLeading,
			colTrailing,
			maxColWidth,
			fullWidth,
		])

		timestampChip.translatesAutoresizingMaskIntoConstraints = false
		timestampWrapper.addSubview(timestampChip)
		NSLayoutConstraint.activate([
			timestampChip.centerXAnchor.constraint(equalTo: timestampWrapper.centerXAnchor),
			timestampChip.topAnchor.constraint(equalTo: timestampWrapper.topAnchor, constant: 6),
			timestampChip.bottomAnchor.constraint(equalTo: timestampWrapper.bottomAnchor, constant: -6),
		])

		avatarView.contentMode = .scaleAspectFill
		avatarView.backgroundColor = .tertiarySystemFill
		avatarView.layer.cornerRadius = 17
		avatarView.clipsToBounds = true
		avatarView.isUserInteractionEnabled = true
		avatarView.translatesAutoresizingMaskIntoConstraints = false
		avatarView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleAvatarTap)))

		avatarFallbackIcon.image = UIImage(
			systemName: "person.fill",
			withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1)
		)
		avatarFallbackIcon.tintColor = .secondaryLabel
		avatarFallbackIcon.contentMode = .scaleAspectFit
		avatarFallbackIcon.translatesAutoresizingMaskIntoConstraints = false
		avatarView.addSubview(avatarFallbackIcon)
		NSLayoutConstraint.activate([
			avatarFallbackIcon.centerXAnchor.constraint(equalTo: avatarView.centerXAnchor),
			avatarFallbackIcon.centerYAnchor.constraint(equalTo: avatarView.centerYAnchor),
		])

		bubbleHost.translatesAutoresizingMaskIntoConstraints = false
		bubbleHost.addInteraction(UIContextMenuInteraction(delegate: self))

		rowContainer.addSubview(avatarView)
		rowContainer.addSubview(bubbleHost)

		bubbleMaxWidthConstraint = bubbleHost.widthAnchor.constraint(lessThanOrEqualToConstant: 260)
		bubbleLeadingToAvatar = bubbleHost.leadingAnchor.constraint(equalTo: avatarView.trailingAnchor, constant: AppSpacing.s)
		bubbleTrailingLimitForReceived = bubbleHost.trailingAnchor.constraint(lessThanOrEqualTo: rowContainer.trailingAnchor, constant: -48)
		bubbleTrailingLimitForReceived.priority = UILayoutPriority(999)
		bubbleLeadingToRow = bubbleHost.leadingAnchor.constraint(greaterThanOrEqualTo: rowContainer.leadingAnchor, constant: 48)
		bubbleLeadingToRow.priority = UILayoutPriority(999)
		bubbleTrailingToRow = bubbleHost.trailingAnchor.constraint(equalTo: rowContainer.trailingAnchor)

		NSLayoutConstraint.activate([
			avatarView.leadingAnchor.constraint(equalTo: rowContainer.leadingAnchor),
			avatarView.bottomAnchor.constraint(equalTo: rowContainer.bottomAnchor),
			avatarView.widthAnchor.constraint(equalToConstant: 34),
			avatarView.heightAnchor.constraint(equalToConstant: 34),

			bubbleHost.topAnchor.constraint(equalTo: rowContainer.topAnchor),
			bubbleHost.bottomAnchor.constraint(equalTo: rowContainer.bottomAnchor),
			bubbleHost.heightAnchor.constraint(greaterThanOrEqualToConstant: 34),
			bubbleMaxWidthConstraint,
		])

		// Only linked messages need TextKit hit testing. The bubble owns copy and recall.
		textSurface.translatesAutoresizingMaskIntoConstraints = false
		plainText.numberOfLines = 0
		plainText.lineBreakMode = .byWordWrapping
		plainText.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		recalledLabel.text = String(localized: "[Message recalled]")
		recalledLabel.textColor = .tertiaryLabel
		recalledLabel.translatesAutoresizingMaskIntoConstraints = false

		mediaImageView.contentMode = .scaleAspectFit
		mediaImageView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleImageTap)))
		mediaImageView.clipsToBounds = true
		mediaImageView.layer.cornerCurve = .continuous
		mediaImageView.translatesAutoresizingMaskIntoConstraints = false
		mediaWidthConstraint = mediaImageView.widthAnchor.constraint(equalToConstant: 200)
		mediaWidthConstraint.priority = UILayoutPriority(999)
		mediaHeightConstraint = mediaImageView.heightAnchor.constraint(equalToConstant: 150)
		mediaHeightConstraint.priority = UILayoutPriority(999)

		cardView.translatesAutoresizingMaskIntoConstraints = false

		// Keep all bubble content views attached in bubbleHost; toggle visibility & pre-allocated constraints
		for subview in [textSurface, recalledLabel, mediaImageView, cardView] {
			subview.isHidden = true
			bubbleHost.addSubview(subview)
		}
		textConstraints = makeFillConstraints(for: textSurface, in: bubbleHost)
		recalledConstraints = makeFillConstraints(for: recalledLabel, in: bubbleHost)
		mediaConstraints = makeFillConstraints(for: mediaImageView, in: bubbleHost) + [
			mediaWidthConstraint,
			mediaHeightConstraint,
		]
		cardConstraints = makeFillConstraints(for: cardView, in: bubbleHost)

		rootStack.axis = .vertical
		rootStack.alignment = .fill
		rootStack.spacing = 4
		rootStack.addArrangedSubview(timestampWrapper)
		rootStack.addArrangedSubview(rowContainer)
		rootStack.translatesAutoresizingMaskIntoConstraints = false
		columnContainer.addSubview(rootStack)

		NSLayoutConstraint.activate([
			rootStack.topAnchor.constraint(equalTo: columnContainer.topAnchor, constant: 2),
			rootStack.bottomAnchor.constraint(equalTo: columnContainer.bottomAnchor, constant: -AppSpacing.s),
			rootStack.leadingAnchor.constraint(equalTo: columnContainer.leadingAnchor),
			rootStack.trailingAnchor.constraint(equalTo: columnContainer.trailingAnchor),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		displayedRowID = nil
		UIKitCoverPipeline.cancel(on: avatarView, activeRequest: &activeAvatarRequest)
		avatarFallbackIcon.isHidden = false
		currentMediaURL = nil
		mediaImageView.kf.cancelDownloadTask()
		mediaImageView.image = nil
		mediaImageView.isAccessibilityElement = false
		mediaImageView.accessibilityLabel = nil
		cardView.cancelDownloads()
		currentTextForCopy = nil
		canRecall = false
		onTapAvatar = nil
		onPreviewImage = nil
		onOpenURL = nil
		onRecall = nil
	}

	func configure(
		timestampChip chipText: String?,
		payload: ChatMessagePayload,
		isMine: Bool,
		face: String?,
		bubbleMaxWidth: CGFloat,
		isRegularWidth: Bool,
		canRecall: Bool,
		onTapAvatar: @escaping () -> Void,
		onOpenURL: @escaping (URL) -> Void,
		onPreviewImage: (() -> Void)?,
		onRecall: @escaping () -> Void
	) {
		self.canRecall = canRecall
		self.onTapAvatar = onTapAvatar
		self.onPreviewImage = onPreviewImage
		mediaImageView.isUserInteractionEnabled = onPreviewImage != nil
		mediaImageView.accessibilityTraits = onPreviewImage == nil ? .image : [.image, .button]
		self.onOpenURL = onOpenURL
		self.onRecall = onRecall

		if let chipText {
			timestampWrapper.isHidden = false
			timestampChip.configure(text: chipText, isRegularWidth: isRegularWidth)
		} else {
			timestampWrapper.isHidden = true
		}

		avatarView.isHidden = isMine
		if !isMine {
			configureAvatar(face: face)
		} else {
			UIKitCoverPipeline.cancel(on: avatarView, activeRequest: &activeAvatarRequest)
			avatarFallbackIcon.isHidden = false
		}

		if abs(bubbleMaxWidthConstraint.constant - bubbleMaxWidth) > 0.5 {
			bubbleMaxWidthConstraint.constant = bubbleMaxWidth
		}
		if appliedIsMine != isMine {
			appliedIsMine = isMine
			if isMine {
				bubbleLeadingToAvatar.isActive = false
				bubbleTrailingLimitForReceived.isActive = false
				bubbleLeadingToRow.isActive = true
				bubbleTrailingToRow.isActive = true
			} else {
				bubbleLeadingToRow.isActive = false
				bubbleTrailingToRow.isActive = false
				bubbleLeadingToAvatar.isActive = true
				bubbleTrailingLimitForReceived.isActive = true
			}
		}

		currentTextForCopy = nil

		let isMediaPayload: Bool = {
			switch payload {
			case .image, .sticker: return true
			default: return false
			}
		}()
		if !isMediaPayload {
			currentMediaURL = nil
			mediaImageView.kf.cancelDownloadTask()
			mediaImageView.image = nil
			mediaImageView.isAccessibilityElement = false
			mediaImageView.accessibilityLabel = nil
		}
		if case .card = payload {
			// Card will configure or cancel its own thumbnail download
		} else {
			cardView.cancelDownloads()
		}

		let bodyFont = UIKitFeedFont.font(
			for: .messageBody,
			traitCollection: traitCollection
		)

		switch payload {
		case .recalled:
			if let italicDesc = bodyFont.fontDescriptor.withSymbolicTraits(.traitItalic) {
				recalledLabel.font = UIFont(descriptor: italicDesc, size: bodyFont.pointSize)
			} else {
				recalledLabel.font = bodyFont
			}
			activateBubbleContent(.recalled)

		case .text(let text):
			currentTextForCopy = text.isEmpty ? nil : text
			textSurface.configure(isMine: isMine)
			let links = UIKitDynamicRichTextBuilder.inlineLinks(in: text)
			if links.isEmpty {
				plainText.font = bodyFont
				plainText.textColor = isMine ? .white : .label
				plainText.text = text.isEmpty ? String(localized: "[Unsupported message]") : text
				mountText(plainText)
			} else {
				textView.linkTextAttributes = isMine
					? [.foregroundColor: UIColor.white, .underlineStyle: NSUnderlineStyle.single.rawValue]
					: [.foregroundColor: UIColor.biliAccent]
				textView.attributedText = Self.linkedText(text, links: links, isMine: isMine, font: bodyFont)
				mountText(textView)
			}
			activateBubbleContent(.text)

		case .image(let urlString):
			mediaWidthConstraint.constant = 200
			mediaHeightConstraint.constant = 150
			mediaImageView.backgroundColor = .secondarySystemFill
			mediaImageView.layer.cornerRadius = AppRadius.card
			mediaImageView.isAccessibilityElement = true
			mediaImageView.accessibilityLabel = String(localized: "Image")
			loadMedia(urlString: urlString, size: CGSize(width: 200, height: 150))
			activateBubbleContent(.media)

		case .sticker(let urlString, let altText):
			mediaWidthConstraint.constant = 120
			mediaHeightConstraint.constant = 120
			mediaImageView.backgroundColor = .clear
			mediaImageView.layer.cornerRadius = AppRadius.thumbnail
			mediaImageView.isAccessibilityElement = true
			mediaImageView.accessibilityLabel = altText ?? String(localized: "[Sticker]")
			loadMedia(urlString: urlString, size: CGSize(width: 120, height: 120))
			activateBubbleContent(.media)

		case .card(let card):
			let cardWidth: CGFloat = bubbleMaxWidth > 300 ? min(bubbleMaxWidth - 36, 300) : min(bubbleMaxWidth, 256)
			cardView.configure(
				card: card,
				width: cardWidth,
				isRegularWidth: isRegularWidth,
				onOpenURL: onOpenURL
			)
			activateBubbleContent(.card)

		case .systemNotice:
			activateBubbleContent(nil)
		}
	}

	private func makeFillConstraints(for subview: UIView, in host: UIView) -> [NSLayoutConstraint] {
		[
			subview.topAnchor.constraint(equalTo: host.topAnchor),
			subview.bottomAnchor.constraint(equalTo: host.bottomAnchor),
			subview.leadingAnchor.constraint(equalTo: host.leadingAnchor),
			subview.trailingAnchor.constraint(equalTo: host.trailingAnchor),
		]
	}

	private func activateBubbleContent(_ kind: BubbleContentKind?) {
		guard activeBubbleKind != kind else { return }
		if let previous = activeBubbleKind {
			switch previous {
			case .text:
				textSurface.isHidden = true
				NSLayoutConstraint.deactivate(textConstraints)
			case .recalled:
				recalledLabel.isHidden = true
				NSLayoutConstraint.deactivate(recalledConstraints)
			case .media:
				mediaImageView.isHidden = true
				NSLayoutConstraint.deactivate(mediaConstraints)
			case .card:
				cardView.isHidden = true
				NSLayoutConstraint.deactivate(cardConstraints)
			}
		}
		activeBubbleKind = kind
		if let kind {
			switch kind {
			case .text:
				textSurface.isHidden = false
				NSLayoutConstraint.activate(textConstraints)
			case .recalled:
				recalledLabel.isHidden = false
				NSLayoutConstraint.activate(recalledConstraints)
			case .media:
				mediaImageView.isHidden = false
				NSLayoutConstraint.activate(mediaConstraints)
			case .card:
				cardView.isHidden = false
				NSLayoutConstraint.activate(cardConstraints)
			}
		}
	}

	private func configureAvatar(face: String?) {
		let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
		let request = UIKitCoverPipeline.avatarRequest(
			urlString: face?.httpsURL,
			pointSize: 34,
			scale: scale
		)
		avatarFallbackIcon.isHidden = request.url != nil
		UIKitCoverPipeline.apply(
			to: avatarView,
			request: request,
			activeRequest: &activeAvatarRequest
		)
	}

	private func loadMedia(urlString: String, size: CGSize) {
		let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
		let pixelSize = CGSize(width: size.width * scale, height: size.height * scale)
		let resized = urlString.httpsURL.biliResized(toPixel: pixelSize)
		guard let url = URL(string: resized) else {
			currentMediaURL = nil
			mediaImageView.kf.cancelDownloadTask()
			mediaImageView.image = nil
			return
		}
		if currentMediaURL == resized, mediaImageView.image != nil {
			return
		}
		currentMediaURL = resized
		mediaImageView.kf.cancelDownloadTask()
		mediaImageView.image = nil
		mediaImageView.kf.setImage(
			with: url,
			options: [
				.processor(DownsamplingImageProcessor(size: size)),
				.cacheSerializer(UIKitCoverPipeline.CoverSerializer.shared),
				.scaleFactor(scale),
			]
		)
	}

	private func mountText(_ view: UIView) {
		guard mountedText !== view else { return }
		mountedText?.removeFromSuperview()
		mountedText = view
		view.translatesAutoresizingMaskIntoConstraints = false
		textSurface.addSubview(view)
		NSLayoutConstraint.activate([
			view.topAnchor.constraint(equalTo: textSurface.topAnchor, constant: 9),
			view.bottomAnchor.constraint(equalTo: textSurface.bottomAnchor, constant: -9),
			view.leadingAnchor.constraint(equalTo: textSurface.leadingAnchor, constant: 13),
			view.trailingAnchor.constraint(equalTo: textSurface.trailingAnchor, constant: -13),
		])
	}

	private static func linkedText(_ rawText: String, links: [String: URL], isMine: Bool, font: UIFont) -> NSAttributedString {
		let baseAttrs: [NSAttributedString.Key: Any] = [
			.font: font, .foregroundColor: isMine ? UIColor.white : UIColor.label,
		]
		let runs = EmoteLinkRunCache.shared.runs(rawText, links: links)
		let result = NSMutableAttributedString()
		for run in runs {
			var attrs = baseAttrs
			if let url = run.url {
				attrs[.link] = url
				attrs[.foregroundColor] = isMine ? UIColor.white : UIColor.biliAccent
				if isMine {
					attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
				}
			}
			result.append(NSAttributedString(string: run.text, attributes: attrs))
		}
		return result
	}

	@objc private func handleAvatarTap() {
		onTapAvatar?()
	}

	@objc private func handleImageTap() {
		onPreviewImage?()
	}

	@objc private func handleTextTap(_ recognizer: UITapGestureRecognizer) {
		guard recognizer.state == .ended, mountedText === textView,
			  let attributedText = textView.attributedText,
			  attributedText.length > 0 else { return }
		let location = recognizer.location(in: textView)
		guard let url = linkURL(at: location, in: textView, attributedText: attributedText) else { return }
		onOpenURL?(url)
	}

	private func linkURL(
		at point: CGPoint,
		in textView: UITextView,
		attributedText: NSAttributedString
	) -> URL? {
		let containerPoint = CGPoint(
			x: point.x - textView.textContainerInset.left,
			y: point.y - textView.textContainerInset.top
		)
		let fullRange = NSRange(location: 0, length: attributedText.length)
		var matchedURL: URL?

		if let textLayoutManager = textView.textLayoutManager,
		   let textContentManager = textLayoutManager.textContentManager
		{
			let docStart = textContentManager.documentRange.location
			attributedText.enumerateAttribute(.link, in: fullRange, options: []) { value, range, stop in
				guard let url = (value as? URL) ?? (value as? String).flatMap(URL.init(string:)) else { return }
				guard let start = textContentManager.location(docStart, offsetBy: range.location),
					  let end = textContentManager.location(start, offsetBy: range.length),
					  let textRange = NSTextRange(location: start, end: end) else { return }
				textLayoutManager.ensureLayout(for: textRange)
				textLayoutManager.enumerateTextSegments(
					in: textRange,
					type: .standard,
					options: .rangeNotRequired
				) { _, segmentFrame, _, _ in
					if segmentFrame.insetBy(dx: -4, dy: -4).contains(containerPoint) {
						matchedURL = url
						return false
					}
					return true
				}
				if matchedURL != nil {
					stop.pointee = true
				}
			}
			return matchedURL
		}

		// TextKit 1 fallback
		let layoutManager = textView.layoutManager
		let textContainer = textView.textContainer
		layoutManager.ensureLayout(for: textContainer)
		attributedText.enumerateAttribute(.link, in: fullRange, options: []) { value, range, stop in
			guard let url = (value as? URL) ?? (value as? String).flatMap(URL.init(string:)) else { return }
			let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
			layoutManager.enumerateEnclosingRects(
				forGlyphRange: glyphRange,
				withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
				in: textContainer
			) { rect, rectStop in
				if rect.insetBy(dx: -4, dy: -4).contains(containerPoint) {
					matchedURL = url
					rectStop.pointee = true
				}
			}
			if matchedURL != nil {
				stop.pointee = true
			}
		}
		return matchedURL
	}

	// MARK: - UIContextMenuInteractionDelegate

	func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		configurationForMenuAtLocation location: CGPoint
	) -> UIContextMenuConfiguration? {
		var actions: [UIAction] = []
		if let text = currentTextForCopy, !text.isEmpty {
			actions.append(
				UIAction(
					title: String(localized: "Copy"),
					image: UIImage(systemName: "doc.on.doc")
				) { _ in
					UIPasteboard.general.string = text
				}
			)
		}
		if canRecall {
			actions.append(
				UIAction(
					title: String(localized: "Recall"),
					image: UIImage(systemName: "arrow.uturn.backward"),
					attributes: .destructive
				) { [weak self] _ in
					self?.onRecall?()
				}
			)
		}
		guard !actions.isEmpty else { return nil }
		return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
			UIMenu(children: actions)
		}
	}
}

// MARK: - Rich Card Bubble View

@MainActor
private final class ChatRichCardView: UIControl {
	private let rootStack = UIStackView()
	private let thumbImageView = UIImageView()
	private let thumbDivider = UIView()
	private let bodyContainer = UIView()
	private let bodyStack = UIStackView()
	private let titleLabel = UILabel()
	private let subtitleLabel = UILabel()
	private let modulesDivider = UIView()
	private let modulesStack = UIStackView()
	private let footerDivider = UIView()
	private let footerContainer = UIView()
	private let footerLabel = UILabel()
	private let footerChevron = UIImageView()

	private var widthConstraint: NSLayoutConstraint!
	private var thumbHeightConstraint: NSLayoutConstraint!
	private var actionURL: URL?
	private var onOpenURL: ((URL) -> Void)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .secondarySystemBackground
		layer.cornerRadius = 16
		layer.cornerCurve = .continuous
		layer.borderWidth = AppStroke.hairlineWidth
		clipsToBounds = true
		updateBorderColor()
		registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
			self.updateBorderColor()
		}

		thumbImageView.contentMode = .scaleAspectFill
		thumbImageView.backgroundColor = .tertiarySystemFill
		thumbImageView.clipsToBounds = true
		thumbImageView.isUserInteractionEnabled = false
		thumbImageView.translatesAutoresizingMaskIntoConstraints = false
		thumbHeightConstraint = thumbImageView.heightAnchor.constraint(equalToConstant: 144)
		thumbHeightConstraint.priority = UILayoutPriority(999)
		thumbHeightConstraint.isActive = true

		thumbDivider.backgroundColor = AppDivider.subtle.color
		thumbDivider.isUserInteractionEnabled = false
		AppDivider.constraint(for: thumbDivider).isActive = true

		titleLabel.textColor = .label
		titleLabel.numberOfLines = 2

		subtitleLabel.textColor = .secondaryLabel
		subtitleLabel.numberOfLines = 3

		modulesDivider.backgroundColor = AppDivider.subtle.color
		AppDivider.constraint(for: modulesDivider).isActive = true

		modulesStack.axis = .vertical
		modulesStack.spacing = 6

		bodyStack.axis = .vertical
		bodyStack.alignment = .fill
		bodyStack.spacing = 6
		bodyStack.isUserInteractionEnabled = false
		bodyStack.addArrangedSubview(titleLabel)
		bodyStack.addArrangedSubview(subtitleLabel)
		bodyStack.addArrangedSubview(modulesDivider)
		bodyStack.addArrangedSubview(modulesStack)
		bodyStack.setCustomSpacing(8, after: subtitleLabel)
		bodyStack.setCustomSpacing(8, after: modulesDivider)
		bodyStack.translatesAutoresizingMaskIntoConstraints = false
		bodyContainer.isUserInteractionEnabled = false
		bodyContainer.addSubview(bodyStack)

		footerDivider.backgroundColor = AppDivider.subtle.color
		footerDivider.isUserInteractionEnabled = false
		AppDivider.constraint(for: footerDivider).isActive = true

		footerLabel.textColor = .secondaryLabel
		footerLabel.numberOfLines = 1
		footerChevron.image = UIImage(
			systemName: "chevron.right",
			withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
		)
		footerChevron.tintColor = .tertiaryLabel
		footerChevron.setContentHuggingPriority(.required, for: .horizontal)

		let footerRow = UIStackView(arrangedSubviews: [footerLabel, UIView(), footerChevron])
		footerRow.axis = .horizontal
		footerRow.alignment = .center
		footerRow.spacing = AppSpacing.xs
		footerRow.isUserInteractionEnabled = false
		footerRow.translatesAutoresizingMaskIntoConstraints = false
		footerContainer.isUserInteractionEnabled = false
		footerContainer.addSubview(footerRow)

		rootStack.axis = .vertical
		rootStack.alignment = .fill
		rootStack.spacing = 0
		rootStack.isUserInteractionEnabled = false
		rootStack.addArrangedSubview(thumbImageView)
		rootStack.addArrangedSubview(thumbDivider)
		rootStack.addArrangedSubview(bodyContainer)
		rootStack.addArrangedSubview(footerDivider)
		rootStack.addArrangedSubview(footerContainer)
		rootStack.translatesAutoresizingMaskIntoConstraints = false
		addSubview(rootStack)

		widthConstraint = widthAnchor.constraint(equalToConstant: 256)
		widthConstraint.priority = UILayoutPriority(999)
		NSLayoutConstraint.activate([
			widthConstraint,
			rootStack.topAnchor.constraint(equalTo: topAnchor),
			rootStack.bottomAnchor.constraint(equalTo: bottomAnchor),
			rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
			rootStack.trailingAnchor.constraint(equalTo: trailingAnchor),

			bodyStack.topAnchor.constraint(equalTo: bodyContainer.topAnchor, constant: 11),
			bodyStack.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor, constant: -11),
			bodyStack.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor, constant: 12),
			bodyStack.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor, constant: -12),

			footerRow.topAnchor.constraint(equalTo: footerContainer.topAnchor, constant: 8),
			footerRow.bottomAnchor.constraint(equalTo: footerContainer.bottomAnchor, constant: -9),
			footerRow.leadingAnchor.constraint(equalTo: footerContainer.leadingAnchor, constant: 12),
			footerRow.trailingAnchor.constraint(equalTo: footerContainer.trailingAnchor, constant: -12),
		])

		addTarget(self, action: #selector(handleTap), for: .touchUpInside)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override var isHighlighted: Bool {
		didSet {
			let targetAlpha: CGFloat = isHighlighted ? 0.72 : 1.0
			if UIAccessibility.isReduceMotionEnabled {
				alpha = targetAlpha
			} else {
				UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
					self.alpha = targetAlpha
				}
			}
		}
	}

	private func updateBorderColor() {
		let borderColor = traitCollection.userInterfaceStyle == .dark
			? UIColor.white.withAlphaComponent(0.09)
			: UIColor.label.withAlphaComponent(0.07)
		layer.borderColor = borderColor.resolvedColor(with: traitCollection).cgColor
	}

	func cancelDownloads() {
		thumbImageView.kf.cancelDownloadTask()
		thumbImageView.image = nil
	}

	func configure(
		card: ChatMessageCard,
		width: CGFloat,
		isRegularWidth: Bool,
		onOpenURL: @escaping (URL) -> Void
	) {
		self.actionURL = card.url.flatMap(URL.init(string:))
		self.onOpenURL = onOpenURL

		widthConstraint.constant = width
		let thumbHeight = (width * 9 / 16).rounded()
		thumbHeightConstraint.constant = thumbHeight

		let titleFont = UIKitFeedFont.font(
			for: .messageTitle,
			weight: .semibold,
			traitCollection: traitCollection
		)
		let bodyFont = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traitCollection)
		let metaFont = UIKitFeedFont.font(
			for: .messageMeta,
			traitCollection: traitCollection
		)
		let footerFont = UIFont.systemFont(
			ofSize: UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traitCollection).pointSize,
			weight: .medium
		)

		let hasThumb = !(card.thumb ?? "").isEmpty
		titleLabel.font = titleFont
		titleLabel.text = card.title
		titleLabel.numberOfLines = hasThumb ? 2 : 3

		if let subtitle = card.subtitle, !subtitle.isEmpty {
			subtitleLabel.isHidden = false
			subtitleLabel.font = bodyFont
			subtitleLabel.numberOfLines = hasThumb ? 2 : 4
			subtitleLabel.text = subtitle
		} else {
			subtitleLabel.isHidden = true
		}

		if let thumb = card.thumb, !thumb.isEmpty {
			thumbImageView.isHidden = false
			thumbDivider.isHidden = false
			let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
			let resized = thumb.httpsURL.biliResized(
				toPixel: CGSize(width: width * scale, height: thumbHeight * scale)
			)
			if let url = URL(string: resized) {
				thumbImageView.kf.setImage(
					with: url,
					options: [
						.processor(DownsamplingImageProcessor(size: CGSize(width: width, height: thumbHeight))),
						.cacheSerializer(UIKitCoverPipeline.CoverSerializer.shared),
						.scaleFactor(scale),
					]
				)
			}
		} else {
			thumbImageView.isHidden = true
			thumbDivider.isHidden = true
			thumbImageView.kf.cancelDownloadTask()
			thumbImageView.image = nil
		}

		modulesStack.arrangedSubviews.forEach { modulesStack.removeArrangedSubview($0); $0.removeFromSuperview() }
		let hasModules = !card.modules.isEmpty
		modulesDivider.isHidden = !hasModules
		modulesStack.isHidden = !hasModules
		if hasModules {
			for module in card.modules {
				let itemStack = UIStackView()
				itemStack.axis = .vertical
				itemStack.spacing = 1.5
				if !module.title.isEmpty {
					let lbl = UILabel()
					lbl.font = metaFont
					lbl.textColor = .tertiaryLabel
					lbl.numberOfLines = 0
					lbl.text = module.title
					itemStack.addArrangedSubview(lbl)
				}
				if !module.detail.isEmpty {
					let lbl = UILabel()
					lbl.font = bodyFont
					lbl.textColor = .label
					lbl.numberOfLines = 0
					lbl.text = module.detail
					itemStack.addArrangedSubview(lbl)
				}
				modulesStack.addArrangedSubview(itemStack)
			}
		}

		let isInteractive = actionURL != nil
		footerDivider.isHidden = !isInteractive
		footerContainer.isHidden = !isInteractive
		footerLabel.font = footerFont
		footerLabel.textColor = hasThumb ? .secondaryLabel : .biliAccent
		footerChevron.tintColor = hasThumb ? .tertiaryLabel : .biliAccent
		footerLabel.text = card.jumpText ?? String(localized: "View Details")
		isUserInteractionEnabled = isInteractive
		accessibilityTraits = isInteractive ? .button : .staticText
	}

	@objc private func handleTap() {
		guard let actionURL else { return }
		onOpenURL?(actionURL)
	}
}

// MARK: - System Notice Cell

@MainActor
private final class ChatSystemNoticeTableCell: UITableViewCell, ChatMeasuredHeightCell {
	static let reuseIdentifier = "ChatSystemNoticeTableCell"

	var displayedRowID: Int?
	var displayedMeasurementGeneration: UInt64 = 0

	private let stack = UIStackView()
	private let timestampWrapper = UIView()
	private let timestampChip = ChatTimestampChipView()
	private let hitButton = UIControl()
	private let noticeStack = UIStackView()
	private let noticeLabel = UILabel()
	private let chevronView = UIImageView()
	private var maxWidthConstraint: NSLayoutConstraint!
	private var hitButtonMinHeight: NSLayoutConstraint!

	private var actionURL: URL?
	private var onOpenURL: ((URL) -> Void)?

	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		selectionStyle = .none

		timestampChip.translatesAutoresizingMaskIntoConstraints = false
		timestampWrapper.addSubview(timestampChip)
		NSLayoutConstraint.activate([
			timestampChip.centerXAnchor.constraint(equalTo: timestampWrapper.centerXAnchor),
			timestampChip.topAnchor.constraint(equalTo: timestampWrapper.topAnchor, constant: 6),
			timestampChip.bottomAnchor.constraint(equalTo: timestampWrapper.bottomAnchor, constant: -6),
		])

		hitButton.translatesAutoresizingMaskIntoConstraints = false
		hitButton.addTarget(self, action: #selector(handleTap), for: .touchUpInside)

		noticeLabel.textAlignment = .center
		noticeLabel.numberOfLines = 0

		chevronView.image = UIImage(
			systemName: "chevron.right",
			withConfiguration: UIImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
		)
		chevronView.tintColor = .biliAccent
		chevronView.setContentHuggingPriority(.required, for: .horizontal)

		noticeStack.axis = .horizontal
		noticeStack.alignment = .center
		noticeStack.spacing = 4
		noticeStack.isUserInteractionEnabled = false
		noticeStack.addArrangedSubview(noticeLabel)
		noticeStack.addArrangedSubview(chevronView)
		noticeStack.translatesAutoresizingMaskIntoConstraints = false
		hitButton.addSubview(noticeStack)

		NSLayoutConstraint.activate([
			noticeStack.topAnchor.constraint(greaterThanOrEqualTo: hitButton.topAnchor, constant: 4),
			noticeStack.bottomAnchor.constraint(lessThanOrEqualTo: hitButton.bottomAnchor, constant: -4),
			noticeStack.centerYAnchor.constraint(equalTo: hitButton.centerYAnchor),
			noticeStack.leadingAnchor.constraint(equalTo: hitButton.leadingAnchor, constant: 10),
			noticeStack.trailingAnchor.constraint(equalTo: hitButton.trailingAnchor, constant: -10),
		])

		let wrapper = UIView()
		wrapper.addSubview(hitButton)
		maxWidthConstraint = hitButton.widthAnchor.constraint(lessThanOrEqualToConstant: 320)
		hitButtonMinHeight = hitButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 36)
		hitButtonMinHeight.priority = UILayoutPriority(999)
		let hitLeading = hitButton.leadingAnchor.constraint(greaterThanOrEqualTo: wrapper.leadingAnchor, constant: 24)
		hitLeading.priority = UILayoutPriority(999)
		let hitTrailing = hitButton.trailingAnchor.constraint(lessThanOrEqualTo: wrapper.trailingAnchor, constant: -24)
		hitTrailing.priority = UILayoutPriority(999)
		NSLayoutConstraint.activate([
			hitButton.centerXAnchor.constraint(equalTo: wrapper.centerXAnchor),
			hitButton.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 4),
			hitButton.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor, constant: -4),
			hitLeading,
			hitTrailing,
			maxWidthConstraint,
		])

		stack.axis = .vertical
		stack.alignment = .fill
		stack.spacing = 2
		stack.addArrangedSubview(timestampWrapper)
		stack.addArrangedSubview(wrapper)
		stack.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(stack)

		NSLayoutConstraint.activate([
			stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
			stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -AppSpacing.s),
			stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		displayedRowID = nil
		actionURL = nil
		onOpenURL = nil
	}

	func configure(
		timestampChip chipText: String?,
		text: String,
		actionURL: URL?,
		maxWidth: CGFloat,
		isRegularWidth: Bool,
		onOpenURL: @escaping (URL) -> Void
	) {
		self.actionURL = actionURL
		self.onOpenURL = onOpenURL
		maxWidthConstraint.constant = maxWidth

		if let chipText {
			timestampWrapper.isHidden = false
			timestampChip.configure(text: chipText, isRegularWidth: isRegularWidth)
		} else {
			timestampWrapper.isHidden = true
		}

		noticeLabel.font = UIKitFeedFont.font(
			for: .messageMeta,
			traitCollection: traitCollection
		)
		noticeLabel.text = text
		let hasLink = actionURL != nil
		noticeLabel.textColor = hasLink ? .biliAccent : .tertiaryLabel
		chevronView.isHidden = !hasLink
		hitButtonMinHeight.isActive = hasLink
		hitButton.isEnabled = hasLink
		hitButton.isUserInteractionEnabled = hasLink
		hitButton.accessibilityLabel = text
		hitButton.accessibilityTraits = hasLink ? .button : .staticText
	}

	@objc private func handleTap() {
		guard let actionURL else { return }
		onOpenURL?(actionURL)
	}
}

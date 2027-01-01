import Observation
import UIKit

enum LiveChatMode: Equatable {
	case standard(isWide: Bool)
	case immersive
}

// MARK: - LiveChatTableViewController

private final class LiveChatScrollFriendlyTableView: UITableView {
	var followPasses = 0

	override func layoutSubviews() {
		super.layoutSubviews()
		guard followPasses > 0, bounds.height > 0 else { return }
		guard !isTracking, !isDragging, !isDecelerating else {
			followPasses = 0
			return
		}
		followPasses -= 1
		let y = max(-adjustedContentInset.top, contentSize.height + adjustedContentInset.bottom - bounds.height)
		if abs(contentOffset.y - y) > 0.5 {
			setContentOffset(CGPoint(x: 0, y: y), animated: false)
		} else {
			followPasses = 0
		}
	}

	override init(frame: CGRect, style: UITableView.Style) {
		super.init(frame: frame, style: style)
		canCancelContentTouches = true
		delaysContentTouches = true
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func touchesShouldCancel(in view: UIView) -> Bool {
		true
	}
}

@MainActor
final class LiveChatTableViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
	private let tableContainer = UIView()
	private let tableView = LiveChatScrollFriendlyTableView(frame: .zero, style: .plain)
	private let emptyStateView = LiveChatEmptyStateView()

	private var mode: LiveChatMode
	private weak var source: LiveRoomViewModel?
	private var observationID: UInt64 = 0
	private var renderingActive = false
	/// Minimum spacing between message-driven table updates. Internal (not private) so tests can read it.
	static let messageFlushInterval: Duration = .milliseconds(100)
	private var pendingFlush: Task<Void, Never>?
	private var pendingDeferredRender = false
	private var lastFlush: ContinuousClock.Instant?
	private var messages: [ChatMessage] = []
	private var rowHeights: [UUID: CGFloat] = [:]
	private var onSelectUser: ((Int) -> Void)?

	private var isPinnedToBottom = true {
		didSet {
			if !isPinnedToBottom { tableView.followPasses = 0 }
		}
	}
	private var hasPerformedInitialScroll = false
	private typealias ReadingAnchor = (id: UUID, offsetY: CGFloat)
	private var widthChangeAnchor: ReadingAnchor?
	private var lastTableBoundsWidth: CGFloat = 0
	private var lastTableBoundsHeight: CGFloat = 0
	private var lastSignature: (count: Int, firstID: UUID?, lastID: UUID?) = (0, nil, nil)

	init(mode: LiveChatMode) {
		self.mode = mode
		super.init(nibName: nil, bundle: nil)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .clear

		tableContainer.backgroundColor = .clear
		tableContainer.clipsToBounds = true
		tableContainer.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(tableContainer)

		tableView.backgroundColor = .clear
		tableView.separatorStyle = .none
		tableView.allowsSelection = false
		tableView.keyboardDismissMode = .interactive
		tableView.contentInsetAdjustmentBehavior = .never
		tableView.rowHeight = UITableView.automaticDimension
		tableView.estimatedRowHeight = 32
		tableView.sectionHeaderTopPadding = 0
		tableView.dataSource = self
		tableView.delegate = self
		tableView.translatesAutoresizingMaskIntoConstraints = false

		tableView.register(LiveChatMessageCell.self, forCellReuseIdentifier: LiveChatMessageCell.reuseIdentifier)
		tableView.register(LiveChatSuperChatCell.self, forCellReuseIdentifier: LiveChatSuperChatCell.reuseIdentifier)

		tableContainer.addSubview(tableView)

		NSLayoutConstraint.activate([
			tableContainer.topAnchor.constraint(equalTo: view.topAnchor),
			tableContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			tableContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			tableContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),

			tableView.topAnchor.constraint(equalTo: tableContainer.topAnchor),
			tableView.leadingAnchor.constraint(equalTo: tableContainer.leadingAnchor),
			tableView.trailingAnchor.constraint(equalTo: tableContainer.trailingAnchor),
			tableView.bottomAnchor.constraint(equalTo: tableContainer.bottomAnchor),
		])

		registerForTraitChanges([
			UITraitPreferredContentSizeCategory.self,
			UITraitUserInterfaceStyle.self,
		]) { (self: Self, _) in
			self.emptyStateView.refreshFonts()
			self.reloadLayout(anchor: self.readingAnchor())
		}

		applyModeStyling()
	}

	private func readingAnchor() -> ReadingAnchor? {
		guard !isPinnedToBottom, !messages.isEmpty else { return nil }
		let top = tableView.contentOffset.y + tableView.adjustedContentInset.top
		let probe = top + 0.5 / max(1, traitCollection.displayScale)
		guard let paths = tableView.indexPathsForVisibleRows,
			  let path = paths.last(where: { tableView.rectForRow(at: $0).minY <= probe }) ?? paths.first,
			  messages.indices.contains(path.row) else { return nil }
		return (messages[path.row].id, tableView.rectForRow(at: path).minY - tableView.contentOffset.y)
	}

	private func reloadLayout(anchor: ReadingAnchor?) {
		rowHeights.removeAll(keepingCapacity: true)
		UIView.performWithoutAnimation {
			tableView.reloadData()
			if isPinnedToBottom {
				scrollToBottomIfNeeded()
			} else if let anchor, let row = messages.firstIndex(where: { $0.id == anchor.id }) {
				restoreAnchor(row: row, offsetY: anchor.offsetY)
			}
		}
	}

	override func viewWillLayoutSubviews() {
		super.viewWillLayoutSubviews()
		let width = tableView.bounds.width
		guard width > 0, view.bounds.width > 0, abs(view.bounds.width - width) > 0.5 else { return }
		widthChangeAnchor = readingAnchor()
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()

		let currentWidth = tableView.bounds.width
		let currentHeight = tableView.bounds.height
		let boundsWidthChanged = lastTableBoundsWidth > 0 && abs(currentWidth - lastTableBoundsWidth) > 0.5
		let boundsHeightChanged = abs(currentHeight - lastTableBoundsHeight) > 0.5
		if currentWidth > 0 {
			lastTableBoundsWidth = currentWidth
		}
		if boundsHeightChanged {
			lastTableBoundsHeight = currentHeight
		}

		let anchor = widthChangeAnchor
		widthChangeAnchor = nil
		if boundsWidthChanged || anchor != nil, currentWidth > 0, !messages.isEmpty {
			reloadLayout(anchor: anchor ?? readingAnchor())
			return
		}

		if !messages.isEmpty, currentHeight > 0 {
			if !hasPerformedInitialScroll, isPinnedToBottom {
				hasPerformedInitialScroll = true
				scrollToBottomIfNeeded()
			} else if boundsHeightChanged, isPinnedToBottom {
				scrollToBottomIfNeeded()
			}
		}
	}

	func bind(_ model: LiveRoomViewModel, mode: LiveChatMode, active: Bool = true,
			  onSelectUser: @escaping (Int) -> Void) {
		loadViewIfNeeded()
		self.onSelectUser = onSelectUser
		guard source !== model || renderingActive != active || (active && self.mode != mode) else { return }
		if source !== model {
			isPinnedToBottom = true
			hasPerformedInitialScroll = false
		}
		source = model
		renderingActive = active
		observationID &+= 1
		tableView.followPasses = 0
		cancelPendingFlush()
		// Keep the visible rows and reading position. On return, reconcile just
		// the current window of messages without replaying the hidden burst.
		guard active else { return }
		observeMessages(mode: mode, id: observationID)
	}

	func unbind() {
		observationID &+= 1
		tableView.followPasses = 0
		cancelPendingFlush()
		renderingActive = false
		source = nil
		onSelectUser = nil
	}

	private func cancelPendingFlush() {
		pendingFlush?.cancel()
		pendingFlush = nil
	}

	private func observeMessages(mode: LiveChatMode, id: UInt64, coalesce: Bool = false) {
		guard id == observationID, let source else { return }
		if coalesce, let last = lastFlush {
			let elapsed = ContinuousClock.now - last
			let previous = self.messages.last?.id
			let messages = source.chatMessages
			let burst = messages.count > 24 && !messages.suffix(24).contains { $0.id == previous }
			let interval = burst ? Self.messageFlushInterval * 2 : Self.messageFlushInterval
			if elapsed < interval {
				let delay = interval - elapsed
				pendingFlush = Task { @MainActor [weak self] in
					do { try await Task.sleep(for: delay) } catch { return }
					guard !Task.isCancelled, let self, id == self.observationID else { return }
					self.pendingFlush = nil
					self.observeMessages(mode: mode, id: id, coalesce: true)
				}
				return
			}
		}
		// Re-arm only when consuming the latest snapshot, once per flush.
		let messages = withObservationTracking {
			source.chatMessages
		} onChange: { [weak self] in
			Task { @MainActor in self?.observeMessages(mode: mode, id: id, coalesce: true) }
		}
		// Binding is not a burst. The first message after it renders at once.
		lastFlush = coalesce ? .now : nil
		render(messages, mode: mode, incoming: coalesce)
	}

	private func render(_ messages: [ChatMessage], mode: LiveChatMode, incoming: Bool = true) {
		if incoming, self.mode == mode, tableView.isDragging || tableView.isDecelerating {
			pendingDeferredRender = true
			return
		}
		pendingDeferredRender = false
		let visible = mode == .immersive ? LiveChatRenderPolicy.immersiveVisibleMessages(from: messages)
			: LiveChatRenderPolicy.standardVisibleMessages(from: messages)
		update(messages: Array(visible), mode: mode, incoming: incoming)
	}

	private func flushDeferredRenderIfNeeded() {
		guard pendingDeferredRender, !tableView.isDragging, !tableView.isDecelerating,
			  renderingActive, let source else { return }
		pendingDeferredRender = false
		lastFlush = .now
		render(source.chatMessages, mode: mode, incoming: true)
	}

	private func update(messages: [ChatMessage], mode: LiveChatMode, incoming: Bool) {
		let modeChanged = self.mode != mode
		self.mode = mode
		if modeChanged {
			rowHeights.removeAll(keepingCapacity: true)
			applyModeStyling()
		}

		let newSignature = (count: messages.count, firstID: messages.first?.id, lastID: messages.last?.id)
		let dataChanged = newSignature.count != lastSignature.count
			|| newSignature.firstID != lastSignature.firstID
			|| newSignature.lastID != lastSignature.lastID

		guard dataChanged || modeChanged else { return }

		let preservedAnchor = readingAnchor()

		if rowHeights.count > max(128, messages.count * 2) {
			let retained = Set(messages.map(\.id))
			rowHeights = rowHeights.filter { retained.contains($0.key) }
		}
		let oldMessages = self.messages
		self.lastSignature = newSignature

		if incoming, !modeChanged,
		   let diff = Self.incrementalDiff(from: oldMessages, to: messages),
		   tableView.window != nil,
		   tableView.numberOfRows(inSection: 0) == oldMessages.count
		{
			let shouldAnimateIncoming = diff.deletions.isEmpty
				&& !diff.insertions.isEmpty
				&& diff.insertions.count <= 6
				&& isPinnedToBottom
				&& !UIAccessibility.isReduceMotionEnabled && AppMotionPreferences.permitsOptionalEffects

			UIView.performWithoutAnimation {
				tableView.performBatchUpdates({
					self.messages = messages
					if !diff.deletions.isEmpty {
						tableView.deleteRows(at: diff.deletions, with: .none)
					}
					if !diff.insertions.isEmpty {
						tableView.insertRows(at: diff.insertions, with: .none)
					}
				}, completion: { [weak self, revision = observationID] _ in
					MainActor.assumeIsolated {
						guard let self, self.observationID == revision else { return }
						self.updateEmptyState()
						if self.isPinnedToBottom {
							if self.tableView.bounds.height > 0 {
								self.hasPerformedInitialScroll = true
								self.scrollToBottomIfNeeded(animated: shouldAnimateIncoming)
								if shouldAnimateIncoming {
									for indexPath in diff.insertions {
										guard let cell = self.tableView.cellForRow(at: indexPath) else { continue }
										cell.contentView.alpha = 0
										UIView.animate(
											withDuration: 0.22,
											delay: 0,
											options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]
										) {
											cell.contentView.alpha = 1
										}
									}
								}
							}
						} else if !diff.deletions.isEmpty,
								  let anchor = preservedAnchor,
								  let newRow = self.messages.firstIndex(where: { $0.id == anchor.id })
						{
							self.restoreAnchor(row: newRow, offsetY: anchor.offsetY)
						}
					}
				})
			}
			return
		}

		self.messages = messages
		updateEmptyState()

		UIView.performWithoutAnimation {
			tableView.reloadData()
			if isPinnedToBottom {
				if tableView.bounds.height > 0 {
					hasPerformedInitialScroll = true
					scrollToBottomIfNeeded()
				}
			} else if let anchor = preservedAnchor,
					  let newRow = self.messages.firstIndex(where: { $0.id == anchor.id })
			{
				restoreAnchor(row: newRow, offsetY: anchor.offsetY)
			}
		}
	}

	private struct IncrementalDiff {
		let deletions: [IndexPath]
		let insertions: [IndexPath]
	}

	private static func incrementalDiff(
		from oldMessages: [ChatMessage],
		to newMessages: [ChatMessage]
	) -> IncrementalDiff? {
		guard !oldMessages.isEmpty, !newMessages.isEmpty else { return nil }
		let firstNewID = newMessages[0].id
		guard let dropCount = oldMessages.firstIndex(where: { $0.id == firstNewID }) else {
			return nil
		}
		let keptCount = oldMessages.count - dropCount
		guard keptCount > 0, keptCount <= newMessages.count else { return nil }
		for i in 0..<keptCount {
			if oldMessages[dropCount + i].id != newMessages[i].id {
				return nil
			}
		}
		let deletions = (0..<dropCount).map { IndexPath(row: $0, section: 0) }
		let insertions = (keptCount..<newMessages.count).map { IndexPath(row: $0, section: 0) }
		guard !deletions.isEmpty || !insertions.isEmpty else { return nil }
		return IncrementalDiff(deletions: deletions, insertions: insertions)
	}

	private func restoreAnchor(row: Int, offsetY: CGFloat) {
		tableView.layoutIfNeeded()
		let path = IndexPath(row: row, section: 0)
		if tableView.cellForRow(at: path) == nil {
			tableView.scrollToRow(at: path, at: .top, animated: false)
			tableView.layoutIfNeeded()
		}
		let bottom = tableView.contentSize.height + tableView.adjustedContentInset.bottom - tableView.bounds.height
		let target = tableView.rectForRow(at: path).minY - offsetY
		let y = max(-tableView.adjustedContentInset.top, min(bottom, target))
		if abs(y - tableView.contentOffset.y) > 0.5 {
			tableView.setContentOffset(CGPoint(x: 0, y: y), animated: false)
		}
	}

	private func applyModeStyling() {
		switch mode {
		case .standard(let isWide):
			let vInset: CGFloat = isWide ? 8 : 6
			tableView.contentInset = UIEdgeInsets(top: vInset, left: 0, bottom: vInset, right: 0)
			tableView.showsVerticalScrollIndicator = true
		case .immersive:
			tableView.contentInset = UIEdgeInsets(top: 12, left: 0, bottom: 6, right: 0)
			tableView.showsVerticalScrollIndicator = false
		}
		if tableContainer.layer.mask != nil {
			tableContainer.layer.mask = nil
		}
		updateEmptyState()
	}

	private func updateEmptyState() {
		switch mode {
		case .standard:
			tableView.backgroundView = messages.isEmpty ? emptyStateView : nil
		case .immersive:
			tableView.backgroundView = nil
		}
	}

	private func scrollToBottomIfNeeded(animated: Bool = false) {
		guard !messages.isEmpty, tableView.bounds.height > 0 else { return }
		if animated && !UIAccessibility.isReduceMotionEnabled {
			tableView.followPasses = 0
			let settledMaxY = max(
				-tableView.adjustedContentInset.top,
				tableView.contentSize.height + tableView.adjustedContentInset.bottom - tableView.bounds.height
			)
			if abs(tableView.contentOffset.y - settledMaxY) > 0.5 {
				UIView.animate(
					withDuration: 0.22,
					delay: 0,
					options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]
				) {
					self.tableView.setContentOffset(CGPoint(x: 0, y: settledMaxY), animated: false)
				}
			}
			return
		}

		// The next pass can refine the estimated heights of the newly visible rows.
		tableView.followPasses = 2
		tableView.setNeedsLayout()
	}

	// MARK: - UIScrollViewDelegate

	func scrollViewDidScroll(_ scrollView: UIScrollView) {
		guard scrollView.isDragging || scrollView.isDecelerating else { return }
		let maxOffsetY = max(
			-scrollView.adjustedContentInset.top,
			scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height
		)
		let distanceFromBottom = maxOffsetY - scrollView.contentOffset.y
		if isPinnedToBottom {
			if distanceFromBottom > 52 {
				isPinnedToBottom = false
			}
		} else if distanceFromBottom <= 28 {
			isPinnedToBottom = true
		}
	}

	func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
		if !decelerate {
			flushDeferredRenderIfNeeded()
		}
	}

	func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
		flushDeferredRenderIfNeeded()
	}

	func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
		isPinnedToBottom = false
		flushDeferredRenderIfNeeded()
	}

	// MARK: - UITableViewDataSource

	func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		messages.count
	}

	func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
		guard messages.indices.contains(indexPath.row), tableView.bounds.width > 1 else { return 32 }
		let message = messages[indexPath.row]
		if let height = rowHeights[message.id] { return height }
		// During a window replacement only the tail needs precise estimates for following.
		if isPinnedToBottom, messages.count - indexPath.row > max(24, Int(tableView.bounds.height / 16) + 2) {
			return tableView.estimatedRowHeight
		}
		let height = Self.estimatedHeight(message, mode: mode, width: tableView.bounds.width)
		rowHeights[message.id] = height
		return height
	}

	func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
		guard messages.indices.contains(indexPath.row), cell.bounds.height > 0 else { return }
		rowHeights[messages[indexPath.row].id] = cell.bounds.height
	}

	static func estimatedHeight(_ message: ChatMessage, mode: LiveChatMode, width: CGFloat) -> CGFloat {
		let immersive = mode == .immersive
		let wide = mode == .standard(isWide: true)
		let horizontal: CGFloat = immersive ? 24 : (wide ? 36 : 28)
		let vertical: CGFloat = immersive ? 6 : (wide ? 10 : 8)
		let font = message.isSystem ? LiveChatTypography.footnoteItalicFont() : LiveChatTypography.messageFont()
		let superChat = (message.superChatPrice ?? 0) > 0
		let separateHeader = superChat && !immersive
		let sender = message.isSystem || separateHeader || message.uname.isEmpty ? "" : message.uname + ": "
		let badge = message.isSystem ? "◉  " : (message.medalName != nil || superChat ? "▰▰▰ " : "")
		let spacing: CGFloat = immersive ? 2 : 2.5
		let paragraph = LiveChatTypography.paragraphStyle(lineSpacing: spacing)
		let size = CGSize(width: max(1, width - horizontal), height: .greatestFiniteMagnitude)
		let text = (badge + sender + message.text) as NSString
		var body = ceil(text.boundingRect(with: size, options: [.usesLineFragmentOrigin, .usesFontLeading],
										  attributes: [.font: font, .paragraphStyle: paragraph], context: nil).height)
		if immersive && !message.isSystem && !superChat { body = min(body, ceil(3 * font.lineHeight + 2 * spacing)) }
		return vertical + max(ceil(font.lineHeight), body) + (separateHeader ? ceil(font.lineHeight) + 8 : 0)
	}

	func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
		let message = messages[indexPath.row]
		if let price = message.superChatPrice, price > 0 {
			guard let cell = tableView.dequeueReusableCell(
				withIdentifier: LiveChatSuperChatCell.reuseIdentifier,
				for: indexPath
			) as? LiveChatSuperChatCell else {
				return UITableViewCell()
			}
			cell.configure(
				message: message,
				price: price,
				mode: mode,
				onSelectUser: { [weak self] uid in self?.onSelectUser?(uid) }
			)
			return cell
		}

		guard let cell = tableView.dequeueReusableCell(
			withIdentifier: LiveChatMessageCell.reuseIdentifier,
			for: indexPath
		) as? LiveChatMessageCell else {
			return UITableViewCell()
		}
		cell.configure(
			message: message,
			mode: mode,
			onSelectUser: { [weak self] uid in self?.onSelectUser?(uid) }
		)
		return cell
	}
}

// MARK: - Shared Typography & Inline Badge Rendering

@MainActor
private enum LiveChatTypography {
	private static let cachedImmersiveShadow: NSShadow = {
		let shadow = NSShadow()
		shadow.shadowColor = UIColor.black.withAlphaComponent(0.88)
		shadow.shadowBlurRadius = 0
		shadow.shadowOffset = CGSize(width: 0, height: 1)
		return shadow
	}()

	static func immersiveTextShadow() -> NSShadow {
		cachedImmersiveShadow
	}

	static func scaledSystemFont(textStyle: UIFont.TextStyle, weight: UIFont.Weight) -> UIFont {
		let base = UIFont.preferredFont(forTextStyle: textStyle)
		return UIFont.systemFont(ofSize: base.pointSize, weight: weight)
	}

	private enum FontRole: Hashable {
		case message, sender, footnoteItalic, superChatBadge, medalName, medalLevel
	}

	// Fonts are cached per system content-size category and Bold Text setting,
	// the two inputs the trait-less UIFont APIs below resolve against.
	private static var fontCacheCategory: UIContentSizeCategory?
	private static var fontCacheIsBold = false
	private static var fontCache: [FontRole: UIFont] = [:]

	private static func cachedFont(_ role: FontRole, make: () -> UIFont) -> UIFont {
		let category = UIApplication.shared.preferredContentSizeCategory
		let isBold = UIAccessibility.isBoldTextEnabled
		if fontCacheCategory != category || fontCacheIsBold != isBold {
			fontCacheCategory = category
			fontCacheIsBold = isBold
			fontCache.removeAll(keepingCapacity: true)
		}
		if let font = fontCache[role] { return font }
		let font = make()
		fontCache[role] = font
		return font
	}

	static func messageFont() -> UIFont {
		cachedFont(.message) {
			UIFont.preferredFont(forTextStyle: .subheadline)
		}
	}

	static func senderFont() -> UIFont {
		cachedFont(.sender) {
			scaledSystemFont(textStyle: .subheadline, weight: .semibold)
		}
	}

	static func footnoteItalicFont() -> UIFont {
		cachedFont(.footnoteItalic) {
			let base = UIFont.preferredFont(forTextStyle: .footnote)
			if let descriptor = base.fontDescriptor.withSymbolicTraits(.traitItalic) {
				return UIFont(descriptor: descriptor, size: base.pointSize)
			}
			return base
		}
	}

	static func superChatBadgeFont() -> UIFont {
		cachedFont(.superChatBadge) {
			let base = UIFont.preferredFont(forTextStyle: .caption2)
			return UIFont.monospacedDigitSystemFont(ofSize: base.pointSize, weight: .bold)
		}
	}

	static func medalNameFont() -> UIFont {
		cachedFont(.medalName) {
			UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 10, weight: .medium))
		}
	}

	static func medalLevelFont() -> UIFont {
		cachedFont(.medalLevel) {
			UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 10, weight: .bold))
		}
	}

	private static let paragraphStyleStandard: NSParagraphStyle = {
		let p = NSMutableParagraphStyle()
		p.lineSpacing = 2.5
		p.lineBreakMode = .byWordWrapping
		return p
	}()

	private static let paragraphStyleImmersive: NSParagraphStyle = {
		let p = NSMutableParagraphStyle()
		p.lineSpacing = 2.0
		p.lineBreakMode = .byWordWrapping
		return p
	}()

	static func paragraphStyle(lineSpacing: CGFloat = 2.5) -> NSParagraphStyle {
		if abs(lineSpacing - 2.5) < 0.01 { return paragraphStyleStandard }
		if abs(lineSpacing - 2.0) < 0.01 { return paragraphStyleImmersive }
		let p = NSMutableParagraphStyle()
		p.lineSpacing = lineSpacing
		p.lineBreakMode = .byWordWrapping
		return p
	}

	static func immersiveAccentColor() -> UIColor {
		var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
		UIColor.biliAccent.getRed(&r, green: &g, blue: &b, alpha: &a)
		return UIColor(
			red: r + (1 - r) * 0.28,
			green: g + (1 - g) * 0.28,
			blue: b + (1 - b) * 0.28,
			alpha: a
		)
	}
}

@MainActor
private enum LiveChatInlineBadgeCache {
	private struct MedalKey: Hashable {
		let name: String
		let level: Int
		let color: Int
		let pointSizeTenths: Int
		let scaleTenths: Int
	}

	private struct PriceKey: Hashable {
		let price: Int
		let colorHex: UInt32
		let pointSizeTenths: Int
		let scaleTenths: Int
	}

	private static var medalCache: [MedalKey: UIImage] = [:]
	private static var priceCache: [PriceKey: UIImage] = [:]

	static func medalImage(name: String, level: Int, color: Int?, scale: CGFloat) -> UIImage {
		let nameFont = LiveChatTypography.medalNameFont()
		let levelFont = LiveChatTypography.medalLevelFont()
		let colorKey = color ?? -1
		let key = MedalKey(
			name: name,
			level: level,
			color: colorKey,
			pointSizeTenths: Int((nameFont.pointSize * 10).rounded()),
			scaleTenths: Int((max(1, scale) * 10).rounded())
		)
		if let cached = medalCache[key] { return cached }

		let bgColor: UIColor = if let color {
			UIColor(
				red: CGFloat((color >> 16) & 0xFF) / 255.0,
				green: CGFloat((color >> 8) & 0xFF) / 255.0,
				blue: CGFloat(color & 0xFF) / 255.0,
				alpha: 0.92
			)
		} else {
			.secondaryLabel
		}

		let nameAttr = NSAttributedString(
			string: name,
			attributes: [.font: nameFont, .foregroundColor: UIColor.white]
		)
		let levelAttr = NSAttributedString(
			string: "\(level)",
			attributes: [.font: levelFont, .foregroundColor: UIColor.white]
		)
		let nameSize = nameAttr.size()
		let levelSize = levelAttr.size()
		let hPad: CGFloat = 5
		let gap: CGFloat = 3
		let vPad: CGFloat = 1.5
		let width = ceil(hPad * 2 + nameSize.width + gap + levelSize.width)
		let height = ceil(max(nameSize.height, levelSize.height) + vPad * 2)

		let format = UIGraphicsImageRendererFormat()
		format.scale = max(1, scale)
		format.opaque = false
		let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { _ in
			let rect = CGRect(x: 0, y: 0, width: width, height: height)
			let path = UIBezierPath(roundedRect: rect, cornerRadius: AppRadius.badge)
			bgColor.setFill()
			path.fill()

			let nameY = (height - nameSize.height) * 0.5
			let levelY = (height - levelSize.height) * 0.5
			nameAttr.draw(at: CGPoint(x: hPad, y: nameY))
			levelAttr.draw(at: CGPoint(x: hPad + nameSize.width + gap, y: levelY))
		}

		if medalCache.count >= 256 { medalCache.removeAll(keepingCapacity: true) }
		medalCache[key] = image
		return image
	}

	static func superChatPriceImage(price: Int, accent: UIColor, scale: CGFloat) -> UIImage {
		let font = LiveChatTypography.superChatBadgeFont()
		var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
		accent.getRed(&r, green: &g, blue: &b, alpha: &a)
		let hex = (UInt32((r * 255).rounded()) << 16) | (UInt32((g * 255).rounded()) << 8) | UInt32((b * 255).rounded())
		let key = PriceKey(
			price: price,
			colorHex: hex,
			pointSizeTenths: Int((font.pointSize * 10).rounded()),
			scaleTenths: Int((max(1, scale) * 10).rounded())
		)
		if let cached = priceCache[key] { return cached }

		let attr = NSAttributedString(
			string: "SC ¥\(price)",
			attributes: [.font: font, .foregroundColor: UIColor.white]
		)
		let textSize = attr.size()
		let hPad: CGFloat = 6
		let vPad: CGFloat = 2
		let width = ceil(textSize.width + hPad * 2)
		let height = ceil(textSize.height + vPad * 2)

		let format = UIGraphicsImageRendererFormat()
		format.scale = max(1, scale)
		format.opaque = false
		let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { _ in
			let rect = CGRect(x: 0, y: 0, width: width, height: height)
			let path = UIBezierPath(roundedRect: rect, cornerRadius: AppRadius.badge)
			accent.setFill()
			path.fill()
			attr.draw(at: CGPoint(x: hPad, y: (height - textSize.height) * 0.5))
		}

		if priceCache.count >= 64 { priceCache.removeAll(keepingCapacity: true) }
		priceCache[key] = image
		return image
	}

	static func centeredAttachment(image: UIImage, relativeTo font: UIFont) -> NSAttributedString {
		let attachment = NSTextAttachment()
		attachment.image = image
		let yOffset = ((font.capHeight - image.size.height) * 0.5).rounded()
		attachment.bounds = CGRect(x: 0, y: yOffset, width: image.size.width, height: image.size.height)
		return NSAttributedString(attachment: attachment)
	}
}

/// Zero-inset `UILabel`-backed tap control for standard SuperChat headers.
@MainActor
private final class LiveChatSenderButton: UIControl {
	private let titleLabel = UILabel()

	override var forFirstBaselineLayout: UIView { titleLabel }
	override var forLastBaselineLayout: UIView { titleLabel }

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear
		isAccessibilityElement = true

		titleLabel.numberOfLines = 1
		titleLabel.lineBreakMode = .byTruncatingTail
		titleLabel.adjustsFontForContentSizeCategory = true
		titleLabel.isUserInteractionEnabled = false
		titleLabel.translatesAutoresizingMaskIntoConstraints = false
		addSubview(titleLabel)

		NSLayoutConstraint.activate([
			titleLabel.topAnchor.constraint(equalTo: topAnchor),
			titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor),
			titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
			titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override var isHighlighted: Bool {
		didSet {
			alpha = (isEnabled && isHighlighted) ? 0.55 : 1.0
		}
	}

	override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
		guard isEnabled else { return false }
		return bounds.insetBy(dx: -4, dy: -6).contains(point)
	}

	func configure(text: String, font: UIFont, color: UIColor, isEnabled: Bool) {
		self.isEnabled = isEnabled
		self.alpha = 1.0
		accessibilityTraits = isEnabled ? .button : .staticText
		titleLabel.font = font
		titleLabel.textColor = color
		titleLabel.text = text
	}
}

/// Self-rounding badge container for standard SuperChat price tag.
@MainActor
private final class SuperChatBadgeContainer: UIView {
	override init(frame: CGRect) {
		super.init(frame: frame)
		layer.cornerRadius = AppRadius.badge
		layer.cornerCurve = .continuous
		clipsToBounds = true
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}
}

// MARK: - Empty State View

@MainActor
private final class LiveChatEmptyStateView: UIView {
	private let icon = UIImageView()
	private let label = UILabel()

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear

		icon.tintColor = .tertiaryLabel
		icon.contentMode = .scaleAspectFit

		label.text = String(localized: "Chat messages will appear here")
		label.textColor = .tertiaryLabel
		label.textAlignment = .center
		label.numberOfLines = 0
		label.adjustsFontForContentSizeCategory = true

		refreshFonts()

		let stack = UIStackView(arrangedSubviews: [icon, label])
		stack.axis = .vertical
		stack.alignment = .center
		stack.spacing = AppSpacing.s
		stack.translatesAutoresizingMaskIntoConstraints = false
		addSubview(stack)

		NSLayoutConstraint.activate([
			stack.centerXAnchor.constraint(equalTo: centerXAnchor),
			stack.centerYAnchor.constraint(equalTo: centerYAnchor),
			stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: AppSpacing.xl),
			stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -AppSpacing.xl),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	func refreshFonts() {
		icon.image = UIImage(
			systemName: "bubble.left.and.bubble.right",
			withConfiguration: UIImage.SymbolConfiguration(textStyle: .title2)
		)
		label.font = .preferredFont(forTextStyle: .footnote)
	}
}

// MARK: - Inline Text Hit-Test Helper

@MainActor
private enum LiveChatLabelHitTest {
	static func isPoint(_ point: CGPoint, inCharacterRange range: NSRange, of label: UILabel) -> Bool {
		guard range.location != NSNotFound,
			  range.length > 0,
			  let attributed = label.attributedText,
			  attributed.length >= range.location + range.length,
			  label.bounds.width > 1,
			  label.bounds.height > 1
		else { return false }

		let storage = NSTextStorage(attributedString: attributed)
		let manager = NSLayoutManager()
		let container = NSTextContainer(size: CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
		container.lineFragmentPadding = 0
		container.maximumNumberOfLines = label.numberOfLines
		container.lineBreakMode = label.lineBreakMode
		manager.addTextContainer(container)
		storage.addLayoutManager(manager)
		manager.ensureLayout(for: container)

		let usedRect = manager.usedRect(for: container)
		let yOffset = max(0, (label.bounds.height - usedRect.height) * 0.5)
		let adjusted = CGPoint(x: point.x, y: point.y - yOffset)
		guard usedRect.insetBy(dx: -4, dy: -4).contains(adjusted) else { return false }

		let glyphIndex = manager.glyphIndex(for: adjusted, in: container)
		guard glyphIndex < manager.numberOfGlyphs else { return false }
		let glyphRect = manager.boundingRect(forGlyphRange: NSRange(location: glyphIndex, length: 1), in: container)
		guard glyphRect.insetBy(dx: -4, dy: -4).contains(adjusted) else { return false }

		let charIndex = manager.characterIndexForGlyph(at: glyphIndex)
		return NSLocationInRange(charIndex, range)
	}
}

// MARK: - Normal & System Message Cell (Inline Rich-Text Flow)

@MainActor
private final class LiveChatMessageCell: UITableViewCell {
	static let reuseIdentifier = "LiveChatMessageCell"

	private let contentLabel = UILabel()
	private var leadingConstraint: NSLayoutConstraint!
	private var trailingConstraint: NSLayoutConstraint!
	private var topConstraint: NSLayoutConstraint!
	private var bottomConstraint: NSLayoutConstraint!

	private var currentUID: Int = 0
	private var tappableSenderRange = NSRange(location: NSNotFound, length: 0)
	private var onSelectUser: ((Int) -> Void)?

	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		selectionStyle = .none

		contentLabel.numberOfLines = 0
		contentLabel.lineBreakMode = .byTruncatingTail
		contentLabel.adjustsFontForContentSizeCategory = true
		contentLabel.isUserInteractionEnabled = true
		contentLabel.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(contentLabel)

		let tap = UITapGestureRecognizer(target: self, action: #selector(handleLabelTap(_:)))
		contentLabel.addGestureRecognizer(tap)

		leadingConstraint = contentLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14)
		trailingConstraint = contentLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14)
		topConstraint = contentLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4)
		bottomConstraint = contentLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4)

		NSLayoutConstraint.activate([
			leadingConstraint,
			trailingConstraint,
			topConstraint,
			bottomConstraint,
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		contentView.layer.removeAllAnimations()
		contentView.alpha = 1.0
		onSelectUser = nil
		currentUID = 0
		tappableSenderRange = NSRange(location: NSNotFound, length: 0)
	}

	private struct RenderCacheKey: Hashable {
		let messageID: UUID
		let isImmersive: Bool
		let scaleTenths: Int
		let categoryRaw: String
	}

	private struct CachedRender {
		let attributed: NSAttributedString
		let tappableSenderRange: NSRange
		let accessibilityLabel: String
	}

	private static var renderCacheCurrent: [RenderCacheKey: CachedRender] = [:]
	private static var renderCachePrevious: [RenderCacheKey: CachedRender] = [:]
	private static let memoryObserverInstalled: Void = {
		NotificationCenter.default.addObserver(
			forName: UIApplication.didReceiveMemoryWarningNotification,
			object: nil,
			queue: .main
		) { _ in
			MainActor.assumeIsolated {
				renderCacheCurrent.removeAll(keepingCapacity: false)
				renderCachePrevious.removeAll(keepingCapacity: false)
			}
		}
	}()

	private static func cachedRender(for key: RenderCacheKey) -> CachedRender? {
		if let hit = renderCacheCurrent[key] { return hit }
		if let hit = renderCachePrevious[key] {
			renderCacheCurrent[key] = hit
			return hit
		}
		return nil
	}

	private static func storeRender(_ entry: CachedRender, for key: RenderCacheKey) {
		_ = memoryObserverInstalled
		if renderCacheCurrent.count >= 256 {
			renderCachePrevious = renderCacheCurrent
			renderCacheCurrent.removeAll(keepingCapacity: true)
		}
		renderCacheCurrent[key] = entry
	}

	func configure(
		message: ChatMessage,
		mode: LiveChatMode,
		onSelectUser: @escaping (Int) -> Void
	) {
		self.currentUID = message.uid
		self.onSelectUser = onSelectUser

		let isImmersive: Bool
		switch mode {
		case .standard(let isWide):
			isImmersive = false
			let hInset: CGFloat = isWide ? 18 : 14
			let vPad: CGFloat = isWide ? 5 : 4
			if leadingConstraint.constant != hInset { leadingConstraint.constant = hInset }
			if trailingConstraint.constant != -hInset { trailingConstraint.constant = -hInset }
			if topConstraint.constant != vPad { topConstraint.constant = vPad }
			if bottomConstraint.constant != -vPad { bottomConstraint.constant = -vPad }
		case .immersive:
			isImmersive = true
			if leadingConstraint.constant != 12 { leadingConstraint.constant = 12 }
			if trailingConstraint.constant != -12 { trailingConstraint.constant = -12 }
			if topConstraint.constant != 3 { topConstraint.constant = 3 }
			if bottomConstraint.constant != -3 { bottomConstraint.constant = -3 }
		}

		let scale = UIKitCoverPipeline.resolvedDisplayScale(for: self)
		if !message.isSystem {
			contentLabel.numberOfLines = isImmersive ? 3 : 0
			let key = RenderCacheKey(
				messageID: message.id,
				isImmersive: isImmersive,
				scaleTenths: Int((scale * 10).rounded()),
				categoryRaw: traitCollection.preferredContentSizeCategory.rawValue
			)
			if let cached = Self.cachedRender(for: key) {
				tappableSenderRange = cached.tappableSenderRange
				contentLabel.attributedText = cached.attributed
				contentLabel.accessibilityLabel = cached.accessibilityLabel
				return
			}
			let shadow = isImmersive ? LiveChatTypography.immersiveTextShadow() : nil
			let result = NSMutableAttributedString()
			let paragraph = LiveChatTypography.paragraphStyle(lineSpacing: isImmersive ? 2 : 2.5)
			let senderFont = LiveChatTypography.senderFont()
			let msgFont = LiveChatTypography.messageFont()
			let senderColor = isImmersive ? LiveChatTypography.immersiveAccentColor() : .biliAccent
			let msgColor: UIColor = isImmersive ? .white : .label

			if let name = message.medalName, !name.isEmpty, let level = message.medalLevel {
				let badgeImage = LiveChatInlineBadgeCache.medalImage(
					name: name,
					level: level,
					color: message.medalColor,
					scale: scale
				)
				result.append(LiveChatInlineBadgeCache.centeredAttachment(image: badgeImage, relativeTo: senderFont))
				result.append(NSAttributedString(string: " ", attributes: [.font: senderFont]))
			}

			let senderStart = result.length
			var senderAttrs: [NSAttributedString.Key: Any] = [
				.font: senderFont,
				.foregroundColor: senderColor,
				.paragraphStyle: paragraph,
			]
			if let shadow { senderAttrs[.shadow] = shadow }
			let senderDisplay = message.uname.isEmpty ? "" : "\(message.uname): "
			result.append(NSAttributedString(string: senderDisplay, attributes: senderAttrs))
			let senderRange = message.uid > 0 && !message.uname.isEmpty
				? NSRange(location: senderStart, length: (message.uname as NSString).length)
				: NSRange(location: NSNotFound, length: 0)

			var msgAttrs: [NSAttributedString.Key: Any] = [
				.font: msgFont,
				.foregroundColor: msgColor,
				.paragraphStyle: paragraph,
			]
			if let shadow { msgAttrs[.shadow] = shadow }
			result.append(NSAttributedString(string: message.text, attributes: msgAttrs))
			result.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: result.length))

			let a11y = message.uname.isEmpty ? message.text : "\(message.uname): \(message.text)"
			let entry = CachedRender(attributed: result, tappableSenderRange: senderRange, accessibilityLabel: a11y)
			Self.storeRender(entry, for: key)
			tappableSenderRange = senderRange
			contentLabel.attributedText = result
			contentLabel.accessibilityLabel = a11y
			return
		}

		let shadow = isImmersive ? LiveChatTypography.immersiveTextShadow() : nil
		let result = NSMutableAttributedString()
		let paragraph = LiveChatTypography.paragraphStyle(lineSpacing: isImmersive ? 2 : 2.5)
		tappableSenderRange = NSRange(location: NSNotFound, length: 0)
		contentLabel.numberOfLines = 0
		let font = LiveChatTypography.footnoteItalicFont()
		let color: UIColor = isImmersive ? UIColor.white.withAlphaComponent(0.88) : .secondaryLabel

		let iconConfig = UIImage.SymbolConfiguration(font: font)
		if let icon = UIImage(systemName: "info.circle.fill", withConfiguration: iconConfig)?
			.withTintColor(color, renderingMode: .alwaysOriginal)
		{
			result.append(LiveChatInlineBadgeCache.centeredAttachment(image: icon, relativeTo: font))
			result.append(NSAttributedString(string: "  ", attributes: [.font: font]))
		}
		var attrs: [NSAttributedString.Key: Any] = [
			.font: font,
			.foregroundColor: color,
			.paragraphStyle: paragraph,
		]
		if let shadow { attrs[.shadow] = shadow }
		result.append(NSAttributedString(string: message.text, attributes: attrs))
		contentLabel.attributedText = result
		contentLabel.accessibilityLabel = message.text
	}

	@objc private func handleLabelTap(_ gesture: UITapGestureRecognizer) {
		guard currentUID > 0, tappableSenderRange.location != NSNotFound else { return }
		let point = gesture.location(in: contentLabel)
		if LiveChatLabelHitTest.isPoint(point, inCharacterRange: tappableSenderRange, of: contentLabel) {
			onSelectUser?(currentUID)
		}
	}
}

// MARK: - SuperChat Message Cell

@MainActor
private final class LiveChatSuperChatCell: UITableViewCell {
	static let reuseIdentifier = "LiveChatSuperChatCell"

	private let cardView = UIView()

	private let standardContainer = UIStackView()
	private let standardHeader = UIStackView()
	private let standardBadgeContainer = SuperChatBadgeContainer()
	private let standardBadgeLabel = UILabel()
	private let standardSenderButton = LiveChatSenderButton()
	private let standardBodyLabel = UILabel()

	private let immersiveLabel = UILabel()
	private var immersiveSenderRange = NSRange(location: NSNotFound, length: 0)

	private var leadingConstraint: NSLayoutConstraint!
	private var topConstraint: NSLayoutConstraint!
	private var bottomConstraint: NSLayoutConstraint!
	private var standardTrailingConstraint: NSLayoutConstraint!
	private var immersiveTrailingConstraint: NSLayoutConstraint!

	private var standardConstraints: [NSLayoutConstraint] = []
	private var immersiveConstraints: [NSLayoutConstraint] = []
	private var activeIsImmersive: Bool?

	private var currentUID: Int = 0
	private var onSelectUser: ((Int) -> Void)?

	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		selectionStyle = .none

		cardView.layer.cornerCurve = .continuous
		cardView.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(cardView)

		Self.configureBadge(container: standardBadgeContainer, label: standardBadgeLabel)

		standardSenderButton.setContentHuggingPriority(.required, for: .horizontal)
		standardSenderButton.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
		standardSenderButton.addTarget(self, action: #selector(handleSenderTap), for: .touchUpInside)

		standardBodyLabel.font = LiveChatTypography.messageFont()
		standardBodyLabel.adjustsFontForContentSizeCategory = true
		standardBodyLabel.numberOfLines = 0
		standardBodyLabel.setContentCompressionResistancePriority(.required, for: .vertical)

		let headerSpacer = UIView()
		headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

		standardHeader.axis = .horizontal
		standardHeader.alignment = .center
		standardHeader.spacing = 6
		standardHeader.addArrangedSubview(standardBadgeContainer)
		standardHeader.addArrangedSubview(standardSenderButton)
		standardHeader.addArrangedSubview(headerSpacer)

		standardContainer.axis = .vertical
		standardContainer.alignment = .fill
		standardContainer.spacing = 5
		standardContainer.translatesAutoresizingMaskIntoConstraints = false
		standardContainer.addArrangedSubview(standardHeader)
		standardContainer.addArrangedSubview(standardBodyLabel)
		cardView.addSubview(standardContainer)

		immersiveLabel.numberOfLines = 3
		immersiveLabel.lineBreakMode = .byTruncatingTail
		immersiveLabel.adjustsFontForContentSizeCategory = true
		immersiveLabel.isUserInteractionEnabled = true
		immersiveLabel.translatesAutoresizingMaskIntoConstraints = false
		cardView.addSubview(immersiveLabel)

		let immersiveTap = UITapGestureRecognizer(target: self, action: #selector(handleImmersiveTap(_:)))
		immersiveLabel.addGestureRecognizer(immersiveTap)

		leadingConstraint = cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14)
		topConstraint = cardView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4)
		bottomConstraint = cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4)
		standardTrailingConstraint = cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14)
		immersiveTrailingConstraint = cardView.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -12)

		standardConstraints = [
			standardTrailingConstraint,
			standardContainer.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 8),
			standardContainer.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -8),
			standardContainer.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 10),
			standardContainer.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -10),
		]

		immersiveConstraints = [
			immersiveTrailingConstraint,
			immersiveLabel.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 6),
			immersiveLabel.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -6),
			immersiveLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 8),
			immersiveLabel.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -8),
		]

		NSLayoutConstraint.activate([
			leadingConstraint,
			topConstraint,
			bottomConstraint,
		])
		immersiveLabel.isHidden = true
		activeIsImmersive = false
		NSLayoutConstraint.activate(standardConstraints)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		contentView.layer.removeAllAnimations()
		contentView.alpha = 1.0
		onSelectUser = nil
		currentUID = 0
		standardSenderButton.alpha = 1.0
		immersiveSenderRange = NSRange(location: NSNotFound, length: 0)
	}

	private static func configureBadge(container: SuperChatBadgeContainer, label: UILabel) {
		container.setContentHuggingPriority(.required, for: .horizontal)
		container.setContentCompressionResistancePriority(.required, for: .horizontal)

		label.font = LiveChatTypography.superChatBadgeFont()
		label.adjustsFontForContentSizeCategory = true
		label.textColor = .white
		label.numberOfLines = 1
		label.setContentHuggingPriority(.required, for: .horizontal)
		label.setContentCompressionResistancePriority(.required, for: .horizontal)
		label.translatesAutoresizingMaskIntoConstraints = false
		container.addSubview(label)

		NSLayoutConstraint.activate([
			label.topAnchor.constraint(equalTo: container.topAnchor, constant: 2),
			label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -2),
			label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 6),
			label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -6),
		])
	}

	func configure(
		message: ChatMessage,
		price: Int,
		mode: LiveChatMode,
		onSelectUser: @escaping (Int) -> Void
	) {
		self.currentUID = message.uid
		self.onSelectUser = onSelectUser

		let accent = LiveSuperChatColorPolicy.uiColor(hex: message.superChatAccentHex, price: price)
		let badgeText = "SC ¥\(price)"
		let badgeFont = LiveChatTypography.superChatBadgeFont()
		let senderAccessibilityLabel = message.uid > 0
			? String(localized: "Open \(message.uname)'s profile")
			: message.uname

		switch mode {
		case .standard(let isWide):
			if activeIsImmersive != false {
				activeIsImmersive = false
				NSLayoutConstraint.deactivate(immersiveConstraints)
				immersiveLabel.isHidden = true
				standardContainer.isHidden = false
				NSLayoutConstraint.activate(standardConstraints)
			}

			let hInset: CGFloat = isWide ? 18 : 14
			let vPad: CGFloat = isWide ? 5 : 4
			leadingConstraint.constant = hInset
			standardTrailingConstraint.constant = -hInset
			topConstraint.constant = vPad
			bottomConstraint.constant = -vPad

			cardView.backgroundColor = accent.withAlphaComponent(0.12)
			cardView.layer.cornerRadius = 10
			cardView.layer.borderWidth = 0.75
			cardView.layer.borderColor = accent.withAlphaComponent(0.32).cgColor

			standardBadgeContainer.backgroundColor = accent
			standardBadgeLabel.font = badgeFont
			standardBadgeLabel.text = badgeText

			standardSenderButton.configure(
				text: message.uname,
				font: LiveChatTypography.scaledSystemFont(textStyle: .caption1, weight: .semibold),
				color: accent,
				isEnabled: message.uid > 0
			)
			standardSenderButton.accessibilityLabel = senderAccessibilityLabel

			let paragraph = LiveChatTypography.paragraphStyle(lineSpacing: 2.5)
			standardBodyLabel.attributedText = NSAttributedString(
				string: message.text,
				attributes: [
					.font: LiveChatTypography.messageFont(),
					.foregroundColor: UIColor.label,
					.paragraphStyle: paragraph,
				]
			)

		case .immersive:
			if activeIsImmersive != true {
				activeIsImmersive = true
				NSLayoutConstraint.deactivate(standardConstraints)
				standardContainer.isHidden = true
				immersiveLabel.isHidden = false
				NSLayoutConstraint.activate(immersiveConstraints)
			}

			leadingConstraint.constant = 12
			immersiveTrailingConstraint.constant = -12
			topConstraint.constant = 3
			bottomConstraint.constant = -3

			cardView.backgroundColor = accent.withAlphaComponent(0.46)
			cardView.layer.cornerRadius = 10
			cardView.layer.borderWidth = 0.5
			cardView.layer.borderColor = UIColor.white.withAlphaComponent(0.16).cgColor

			let shadow = LiveChatTypography.immersiveTextShadow()
			let senderFont = LiveChatTypography.senderFont()
			let msgFont = LiveChatTypography.messageFont()
			let paragraph = LiveChatTypography.paragraphStyle(lineSpacing: 2)
			let scale = max(1, traitCollection.displayScale)

			let result = NSMutableAttributedString()
			let badgeImage = LiveChatInlineBadgeCache.superChatPriceImage(price: price, accent: accent, scale: scale)
			result.append(LiveChatInlineBadgeCache.centeredAttachment(image: badgeImage, relativeTo: senderFont))
			result.append(NSAttributedString(string: " ", attributes: [.font: senderFont]))

			let senderStart = result.length
			let senderDisplay = message.uname.isEmpty ? "" : "\(message.uname): "
			result.append(NSAttributedString(
				string: senderDisplay,
				attributes: [
					.font: senderFont,
					.foregroundColor: UIColor.white,
					.shadow: shadow,
					.paragraphStyle: paragraph,
				]
			))
			immersiveSenderRange = message.uid > 0 && !message.uname.isEmpty
				? NSRange(location: senderStart, length: (message.uname as NSString).length)
				: NSRange(location: NSNotFound, length: 0)

			result.append(NSAttributedString(
				string: message.text,
				attributes: [
					.font: msgFont,
					.foregroundColor: UIColor.white,
					.shadow: shadow,
					.paragraphStyle: paragraph,
				]
			))
			result.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: result.length))
			immersiveLabel.attributedText = result
			immersiveLabel.accessibilityLabel = "\(badgeText) \(message.uname): \(message.text)"
		}
	}

	@objc private func handleSenderTap() {
		guard currentUID > 0 else { return }
		onSelectUser?(currentUID)
	}

	@objc private func handleImmersiveTap(_ gesture: UITapGestureRecognizer) {
		guard currentUID > 0, immersiveSenderRange.location != NSNotFound else { return }
		let point = gesture.location(in: immersiveLabel)
		if LiveChatLabelHitTest.isPoint(point, inCharacterRange: immersiveSenderRange, of: immersiveLabel) {
			onSelectUser?(currentUID)
		}
	}
}

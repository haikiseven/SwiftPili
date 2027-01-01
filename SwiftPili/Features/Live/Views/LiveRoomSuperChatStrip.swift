import UIKit

private extension LiveSuperChatEvent {
	var bannerColor: UIColor {
		LiveSuperChatColorPolicy.uiColor(hex: backgroundBottomColorHex ?? backgroundColorHex, price: price)
	}
}

@MainActor
final class LiveRoomSuperChatStrip: UIView {
	private let scroll = UIScrollView()
	private let row = UIStackView()
	private let divider = UIView()
	let card = LiveRoomSuperChatCard()
	private(set) var pills: [Int64: LiveRoomSuperChatPill] = [:]
	private(set) var expandedID: Int64?
	private var events: [LiveSuperChatEvent] = []
	private var mode: LiveChatMode = .immersive
	private var ticker: Task<Void, Never>?
	var clockEnabled = true {
		didSet { if oldValue != clockEnabled { updateClock() } }
	}
	private var onSelectUser: ((Int) -> Void)?
	var onHeightChange: (() -> Void)?

	private var inset: CGFloat {
		switch mode {
		case .immersive: 12
		case .standard(let wide): wide ? 18 : 14
		}
	}

	override init(frame: CGRect) {
		super.init(frame: frame)
		clipsToBounds = true
		scroll.showsHorizontalScrollIndicator = false
		scroll.scrollsToTop = false
		scroll.contentInsetAdjustmentBehavior = .never
		row.spacing = 8
		scroll.addSubview(row)
		divider.backgroundColor = AppDivider.subtle.color
		card.close.addTarget(self, action: #selector(collapse), for: .touchUpInside)
		card.user.addTarget(self, action: #selector(openUser), for: .touchUpInside)
		[scroll, card, divider].forEach { addSubview($0) }
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func configure(_ items: [LiveSuperChatEvent], mode: LiveChatMode, now: Date = .now,
				   onSelectUser: @escaping (Int) -> Void) {
		self.onSelectUser = onSelectUser
		guard mode != self.mode || items != events else {
			refresh(at: now)
			return
		}
		self.mode = mode
		events = items
		render(at: now)
	}

	func reset() {
		ticker?.cancel()
		ticker = nil
		onSelectUser = nil
		events = []
		render(at: .now)
		scroll.contentOffset = .zero
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		refresh(at: .now)
	}

	private func updateClock() {
		guard clockEnabled, window != nil, !events.isEmpty else {
			ticker?.cancel()
			ticker = nil
			return
		}
		guard ticker == nil else { return }
		ticker = Task { @MainActor [weak self] in
			while !Task.isCancelled {
				if UIApplication.shared.applicationState != .active {
					await PlayerViewModel.waitUntilAppBecomesActive()
					guard let self, !Task.isCancelled else { return }
					self.refresh(at: .now)
					continue
				}
				let sleepSeconds: TimeInterval = {
					guard ProcessInfo.processInfo.isLowPowerModeEnabled, let self else { return 1 }
					let now = Date.now
					let soonest = self.events.map { $0.remainingSeconds(at: now) }.min() ?? 0
					return soonest > 10 ? 2 : 1
				}()
				do { try await Task.sleep(for: .seconds(sleepSeconds)) } catch { return }
				guard let self, !Task.isCancelled else { return }
				guard UIApplication.shared.applicationState == .active else { continue }
				self.refresh(at: .now)
			}
		}
	}

	func refresh(at now: Date) {
		if events.contains(where: { $0.isExpired(at: now) }) {
			render(at: now)
			return
		}
		var anyWidthChanged = false
		for event in events {
			if pills[event.id]?.updateTime(event, at: now) == true {
				anyWidthChanged = true
			}
			if expandedID == event.id { card.updateTime(event, at: now) }
		}
		if anyWidthChanged { setNeedsLayout() }
		updateClock()
	}

	private func render(at now: Date) {
		let previousCount = events.count
		events.removeAll { $0.isExpired(at: now) }
		let ids = Set(events.map(\.id))
		for id in pills.keys.filter({ !ids.contains($0) }) {
			pills.removeValue(forKey: id)?.removeFromSuperview()
		}
		if let expandedID, !ids.contains(expandedID) { self.expandedID = nil }
		isHidden = events.isEmpty
		divider.isHidden = true
		card.isHidden = expandedID == nil
		for (index, event) in events.enumerated() {
			let pill: LiveRoomSuperChatPill
			if let existing = pills[event.id] {
				pill = existing
			} else {
				pill = LiveRoomSuperChatPill()
				pill.addTarget(self, action: #selector(toggle(_:)), for: .touchUpInside)
				pills[event.id] = pill
			}
			if index >= row.arrangedSubviews.count || row.arrangedSubviews[index] !== pill {
				if pill.superview != nil { row.removeArrangedSubview(pill) }
				row.insertArrangedSubview(pill, at: index)
			}
			let expanded = expandedID == event.id
			pill.configure(event, at: now, immersive: mode == .immersive, expanded: expanded)
			if expanded { card.configure(event, at: now, immersive: mode == .immersive) }
		}
		setNeedsLayout()
		updateClock()
		if previousCount != events.count { onHeightChange?() }
	}

	@objc private func toggle(_ sender: LiveRoomSuperChatPill) {
		guard let id = sender.eventID, pills[id] === sender else { return }
		select(expandedID == id ? nil : id)
	}

	@objc private func collapse() { select(nil) }

	private func select(_ id: Int64?) {
		expandedID = id
		let duration = AppMotionPreferences.current.reducesGeometry ? 0 : (id == nil ? 0.20 : 0.22)
		UIView.animate(withDuration: duration, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
			self.render(at: .now)
			self.onHeightChange?()
		}
	}

	@objc private func openUser() {
		guard let event = events.first(where: { $0.id == expandedID }), event.uid > 0,
			  !event.isExpired(at: .now) else { return }
		onSelectUser?(event.uid)
	}

	private var bottom: CGFloat { mode == .immersive ? 6 : 0 }

	override func sizeThatFits(_ size: CGSize) -> CGSize {
		guard !events.isEmpty else { return .zero }
		let rowHeight = row.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).height
		let cardHeight = card.isHidden ? 0 : 8 + card.preferredHeight(width: max(0, size.width - 2 * inset))
		return CGSize(width: size.width, height: 16 + ceil(rowHeight) + cardHeight + bottom)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		guard !events.isEmpty else { return }
		let size = row.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
		scroll.frame = CGRect(x: 0, y: 8, width: bounds.width, height: ceil(size.height))
		row.frame = CGRect(x: inset, y: 0, width: ceil(size.width), height: scroll.bounds.height)
		scroll.contentSize = CGSize(width: row.frame.maxX + inset, height: scroll.bounds.height)
		let top = scroll.frame.maxY + 8
		card.frame = CGRect(x: inset, y: top, width: max(0, bounds.width - 2 * inset),
							height: max(0, bounds.height - top - 8 - bottom))
		divider.frame = CGRect(x: 0, y: bounds.height - bottom, width: bounds.width, height: bottom)
	}
}

@MainActor
final class LiveRoomSuperChatPill: UIControl {
	private let fill = UIView()
	private let labels = UIStackView()
	private let price = UILabel()
	private let name = UILabel()
	private let remaining = UILabel()
	private(set) var eventID: Int64?
	private(set) var progress: CGFloat = 0

	override init(frame: CGRect) {
		super.init(frame: frame)
		isAccessibilityElement = true
		clipsToBounds = true
		fill.isUserInteractionEnabled = false
		labels.isUserInteractionEnabled = false
		labels.alignment = .center
		labels.spacing = 6
		addSubview(fill)
		addSubview(labels)
		price.font = LiveRoomTypography.font(.caption1, weight: .bold, digits: true)
		name.font = LiveRoomTypography.font(.caption1, weight: .medium)
		remaining.font = LiveRoomTypography.font(.caption2, digits: true)
		for label in [price, name, remaining] {
			label.adjustsFontForContentSizeCategory = true
			labels.addArrangedSubview(label)
		}
		name.widthAnchor.constraint(lessThanOrEqualToConstant: 84).isActive = true
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
			self.invalidateIntrinsicContentSize()
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func configure(_ event: LiveSuperChatEvent, at now: Date, immersive: Bool, expanded: Bool) {
		eventID = event.id
		let accent = event.bannerColor
		backgroundColor = accent.withAlphaComponent(immersive ? 0.55 : 0.20)
		fill.backgroundColor = accent.withAlphaComponent(immersive ? 0.85 : 0.40)
		layer.borderColor = accent.withAlphaComponent(expanded ? 0.95 : 0.45).cgColor
		layer.borderWidth = expanded ? 1.5 : 0.75
		price.text = "¥\(event.price)"
		price.textColor = immersive ? .white : accent
		name.text = event.uname
		name.textColor = immersive ? .white : .label
		remaining.textColor = immersive ? .white.withAlphaComponent(0.85) : .secondaryLabel
		accessibilityTraits = expanded ? [.button, .selected] : .button
		updateTime(event, at: now)
	}

	private var lastRemainingLength = 0

	override var accessibilityLabel: String? {
		get { [price.text, name.text, remaining.text].compactMap { $0 }.joined(separator: ", ") }
		set { super.accessibilityLabel = newValue }
	}

	@discardableResult
	func updateTime(_ event: LiveSuperChatEvent, at now: Date) -> Bool {
		let nextText = "\(event.remainingSeconds(at: now))s"
		let lengthChanged = nextText.count != lastRemainingLength
		if remaining.text != nextText { remaining.text = nextText }
		progress = CGFloat(event.remainingProgress(at: now))
		if lengthChanged {
			lastRemainingLength = nextText.count
			invalidateIntrinsicContentSize()
		}
		setNeedsLayout()
		return lengthChanged
	}

	override var intrinsicContentSize: CGSize {
		let size = labels.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
		return CGSize(width: ceil(size.width) + 20, height: ceil(size.height) + 10)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		layer.cornerRadius = bounds.height / 2
		labels.frame = bounds.insetBy(dx: 10, dy: 5)
		fill.frame = CGRect(x: 0, y: 0, width: bounds.width * progress, height: bounds.height)
		fill.layer.cornerRadius = min(fill.bounds.width, fill.bounds.height) / 2
	}
}

@MainActor
final class LiveRoomSuperChatCard: UIView {
	let user = UIButton(type: .custom)
	let close = UIButton(type: .custom)
	private let price = UILabel()
	private let remaining = UILabel()
	private let header = UIStackView()
	private let bodyScroll = UIScrollView()
	let message = UILabel()
	private var eventID: Int64?

	override init(frame: CGRect) {
		super.init(frame: frame)
		layer.cornerRadius = 12
		layer.cornerCurve = .continuous
		clipsToBounds = true
		user.titleLabel?.font = LiveRoomTypography.font(.caption1, weight: .semibold)
		user.titleLabel?.adjustsFontForContentSizeCategory = true
		user.titleLabel?.lineBreakMode = .byTruncatingTail
		user.setTitleColor(.white, for: .normal)
		user.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		price.font = LiveRoomTypography.font(.caption1, weight: .bold, digits: true)
		price.textColor = .white.withAlphaComponent(0.95)
		remaining.font = LiveRoomTypography.font(.caption2, digits: true)
		remaining.textColor = .white.withAlphaComponent(0.85)
		close.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration:
			UIImage.SymbolConfiguration(textStyle: .caption1)), for: .normal)
		close.tintColor = .white.withAlphaComponent(0.8)
		close.accessibilityLabel = String(localized: "Close")
		header.alignment = .center
		header.spacing = 8
		[user, price, UIView(), remaining, close].forEach { header.addArrangedSubview($0) }
		message.numberOfLines = 0
		message.textColor = .white
		message.font = .preferredFont(forTextStyle: .callout)
		[price, remaining, message].forEach { $0.adjustsFontForContentSizeCategory = true }
		bodyScroll.contentInsetAdjustmentBehavior = .never
		bodyScroll.scrollsToTop = false
		bodyScroll.addSubview(message)
		addSubview(header)
		addSubview(bodyScroll)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func configure(_ event: LiveSuperChatEvent, at now: Date, immersive: Bool) {
		if eventID != event.id { bodyScroll.contentOffset = .zero }
		eventID = event.id
		backgroundColor = event.bannerColor.withAlphaComponent(immersive ? 0.88 : 0.92)
		user.setTitle(event.uname, for: .normal)
		user.isEnabled = event.uid > 0
		price.text = "¥\(event.price)"
		message.text = event.message
		updateTime(event, at: now)
		setNeedsLayout()
	}

	func updateTime(_ event: LiveSuperChatEvent, at now: Date) {
		remaining.text = "\(event.remainingSeconds(at: now))s"
	}

	private var headerHeight: CGFloat { ceil(header.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).height) }

	private func messageHeight(_ width: CGFloat) -> CGFloat {
		ceil(message.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
	}

	func preferredHeight(width: CGFloat) -> CGFloat {
		18 + headerHeight + 6 + messageHeight(max(0, width - 24))
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let width = max(0, bounds.width - 24)
		header.frame = CGRect(x: 12, y: 9, width: width, height: headerHeight)
		let top = header.frame.maxY + 6
		bodyScroll.frame = CGRect(x: 12, y: top, width: width, height: max(0, bounds.height - top - 9))
		message.frame = CGRect(x: 0, y: 0, width: width, height: messageHeight(width))
		bodyScroll.contentSize = message.bounds.size
	}
}

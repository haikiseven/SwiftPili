import UIKit

extension LiveRoomHeaderView {
	func bind(mode: Mode, info: LiveRoomInfo, viewModel: LiveRoomViewModel, availability: LiveRoomAvailability,
			  accent: UIColor, scale: CGFloat, reduceTransparency: Bool,
			  back: @escaping () -> Void, profile: @escaping (Int) -> Void) {
		let auth = AuthManager.shared
		let session = auth.sessionGeneration
		let binding = bindingGeneration
		let canFollow = auth.isLoggedIn && info.uid > 0 && auth.dedeUserID != String(info.uid)
		configure(
			mode: mode, info: info, name: viewModel.broadcasterName, face: viewModel.broadcasterFace,
			availability: availability, following: canFollow ? viewModel.isFollowingBroadcaster : nil,
			busy: viewModel.followRequestInFlight,
			qualities: viewModel.streamUnavailable == nil ? viewModel.availableQualities : [],
			current: viewModel.currentQuality, accent: accent, scale: scale, reduceTransparency: reduceTransparency,
			actions: .init(back: back, profile: profile, follow: { [weak self, weak viewModel] uid in
				Task { @MainActor [weak self, weak viewModel] in
					guard self?.bindingGeneration == binding, let viewModel,
						  auth.sessionGeneration == session, auth.isLoggedIn,
						  auth.dedeUserID != String(uid), viewModel.roomInfo?.uid == uid else { return }
					await viewModel.toggleFollowBroadcaster(mid: uid)
				}
			}, quality: { [viewModel] roomID, qn in
				Task {
					guard viewModel.streamUnavailable == nil,
						  viewModel.availableQualities.contains(where: { $0.qn == qn }) else { return }
					await viewModel.switchQuality(roomID: roomID, quality: qn)
				}
			})
		)
	}
}

@MainActor
final class LiveRoomHeaderView: UIView {
	enum Mode {
		case immersive(roomID: Int, width: CGFloat, safeArea: UIEdgeInsets, accessibilitySize: Bool, textScale: CGFloat)
		case standard(wide: Bool)

		var immersive: Bool {
			if case .immersive = self { return true }
			return false
		}

		var wide: Bool {
			if case .standard(let wide) = self { return wide }
			return false
		}
	}

	struct Actions {
		let back: () -> Void
		let profile: (Int) -> Void
		let follow: (Int) -> Void
		let quality: (Int, Int) -> Void
	}

	let back = LiveRoomGlassButton()
	let host = LiveRoomBroadcasterView()
	let follow = LiveRoomFollowButton()
	let quality = LiveRoomGlassButton()
	let title = UILabel()
	let fallback = UILabel()
	let divider = UIView()
	private let pill = LiveRoomPillSurface()
	private var mode = Mode.standard(wide: false)
	private var budget: LivePortraitHeaderBudget?
	private var actions: Actions?
	private var uid = 0
	private var bindingGeneration = 0
	private var menuGeneration = 0
	private var menuRoom: Int?
	private var menuSelection: Int?
	private var menuItems: [LiveQuality] = []

	override init(frame: CGRect) {
		super.init(frame: frame)
		pill.isUserInteractionEnabled = false
		divider.backgroundColor = AppDivider.subtle.color
		divider.isUserInteractionEnabled = false
		fallback.font = LiveRoomTypography.font(.caption1, weight: .medium)
		fallback.adjustsFontForContentSizeCategory = true
		fallback.textColor = .secondaryLabel
		title.adjustsFontForContentSizeCategory = true
		[pill, back, host, follow, quality, title, fallback, divider].forEach { addSubview($0) }
		quality.showsMenuAsPrimaryAction = true
		back.addAction(UIAction { [weak self] _ in
			guard let self, mode.immersive else { return }
			actions?.back()
		}, for: .touchUpInside)
		host.addAction(UIAction { [weak self] _ in
			guard let self, uid > 0 else { return }
			actions?.profile(uid)
		}, for: .touchUpInside)
		follow.addAction(UIAction { [weak self] _ in
			guard let self, uid > 0, follow.isEnabled, !follow.isHidden else { return }
			actions?.follow(uid)
		}, for: .touchUpInside)
		registerForTraitChanges([
			UITraitPreferredContentSizeCategory.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitLegibilityWeight.self,
		]) { (view: LiveRoomHeaderView, _) in
			view.applyTitleFont()
			view.invalidateIntrinsicContentSize()
			view.setNeedsLayout()
		}
	}

	private func applyTitleFont() {
		let immersive = mode.immersive
		let wide = mode.wide
		title.font = immersive ? LiveRoomTypography.font(.caption1, weight: .medium)
			: UIKitFeedFont.font(for: wide ? .screenTitle : .sectionTitle, weight: .semibold, traitCollection: traitCollection)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func configure(mode: Mode, info: LiveRoomInfo, name: String, face: String?, availability: LiveRoomAvailability,
				   following: Bool?, busy: Bool, qualities: [LiveQuality], current: Int, accent: UIColor,
				   scale: CGFloat, reduceTransparency: Bool, actions: Actions) {
		self.mode = mode
		self.actions = actions
		uid = info.uid
		let immersive = mode.immersive
		let wide = mode.wide
		follow.configure(following: uid > 0 ? following : nil, busy: busy, immersive: immersive, accent: accent)
		back.isHidden = !immersive
		pill.isHidden = !immersive
		divider.isHidden = true
		title.text = info.title
		title.isHidden = immersive && info.title.isEmpty
		title.numberOfLines = immersive ? 1 : 2
		applyTitleFont()
		title.textColor = immersive ? .white.withAlphaComponent(0.90) : .label
		title.layer.shadowOpacity = immersive ? 0.65 : 0
		title.layer.shadowRadius = 2
		title.layer.shadowOffset = CGSize(width: 0, height: 1)
		fallback.text = availability.statusText
		fallback.isHidden = immersive || !qualities.isEmpty || availability.statusText == nil

		let showsPopularity: Bool
		switch mode {
		case let .immersive(roomID, width, safeArea, accessibilitySize, textScale):
			let layout = LivePortraitHostLayout.resolve(width: width, isAccessibilitySize: accessibilitySize)
			showsPopularity = layout.showsPopularity
			let label = qualities.first { $0.qn == current }?.label ?? String(localized: "Auto")
			let followWidth = follow.intrinsicContentSize.width
			let allocation = LivePortraitHeaderBudget.resolve(
				containerWidth: width, leadingSafeAreaInset: safeArea.left, trailingSafeAreaInset: safeArea.right,
				preferredQualityLabelWidth: LiveChromeLabelWidth.estimate(label, textScale: textScale),
				showsQualityLabel: layout.showsQualityLabel, followControlWidth: followWidth,
				showsQualityControl: !qualities.isEmpty)
			budget = allocation
			pill.configure(glass: true, interactive: true, reduceTransparency: reduceTransparency)
			back.configure(icon: NavigationButtonStyle.back, weight: .bold, accessibility: String(localized: "Back"),
						   reduceTransparency: reduceTransparency)
			quality.configure(icon: allocation.showsQualityLabel ? "chevron.down" : "slider.horizontal.3",
							  weight: allocation.showsQualityLabel ? .bold : .regular,
							  accessibility: String(localized: "Video quality \(label)"),
							  reduceTransparency: reduceTransparency, label: allocation.showsQualityLabel ? label : nil,
							  maxWidth: allocation.qualityLabelMaxWidth)
			updateMenu(room: roomID, items: qualities, current: current)
		case .standard:
			showsPopularity = true
			budget = nil
			updateMenu(room: nil, items: [], current: nil)
		}
		host.configure(info: info, host: name, face: face, availability: availability, immersive: immersive,
					   wide: wide, showsPopularity: showsPopularity, scale: scale)
		accessibilityElements = immersive ? [back, host, quality, follow, title] : [title, host, fallback, follow]
		invalidateIntrinsicContentSize()
		setNeedsLayout()
	}

	private func updateMenu(room: Int?, items: [LiveQuality], current: Int?) {
		quality.isHidden = items.isEmpty
		guard room != menuRoom || current != menuSelection || !items.elementsEqual(menuItems, by: {
			$0.qn == $1.qn && $0.label == $1.label
		}) else { return }
		menuRoom = room
		menuSelection = current
		menuItems = items
		// UIKit can keep an already presented menu alive across a room or stream change.
		menuGeneration &+= 1
		guard let room, !items.isEmpty else {
			quality.menu = nil
			return
		}
		let generation = menuGeneration
		quality.menu = UIMenu(children: items.map { item in
			UIAction(title: item.label, state: item.qn == current ? .on : .off) { [weak self] _ in
				guard let self, generation == menuGeneration, item.qn != menuSelection else { return }
				actions?.quality(room, item.qn)
			}
		})
	}

	func unbind() {
		bindingGeneration &+= 1
		actions = nil
		host.avatar.cancel()
		updateMenu(room: nil, items: [], current: nil)
	}

	override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
		let hit = super.hitTest(point, with: event)
		return hit === self ? nil : hit
	}

	private var inset: CGFloat { mode.wide ? 20 : AppSpacing.l }
	private var vertical: CGFloat { mode.wide ? AppSpacing.l : AppSpacing.m }
	private var titleGap: CGFloat { mode.wide ? AppSpacing.m : 10 }
	private var dividerHeight: CGFloat { divider.isHidden ? 0 : AppDivider.thickness(traitCollection) }

	private var pillHeight: CGFloat {
		max(40, max(host.intrinsicContentSize.height, follow.capsuleHeight) + 10)
	}

	private var rowHeight: CGFloat {
		if mode.immersive {
			return max(LivePortraitHeaderBudget.controlSide, pillHeight, quality.isHidden ? 0 : quality.intrinsicContentSize.height)
		}
		return max(host.intrinsicContentSize.height, follow.intrinsicContentSize.height,
				   fallback.isHidden ? 0 : fallback.intrinsicContentSize.height)
	}

	override func sizeThatFits(_ size: CGSize) -> CGSize {
		let height: CGFloat
		if mode.immersive {
			height = rowHeight + (title.isHidden ? 0 : 4 + ceil(title.font.lineHeight))
		} else {
			let textSize = title.sizeThatFits(CGSize(width: max(0, size.width - 2 * inset), height: .greatestFiniteMagnitude))
			height = vertical * 2 + ceil(textSize.height) + titleGap + rowHeight + dividerHeight
		}
		return CGSize(width: size.width, height: height)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		if let budget { layoutImmersive(budget) } else { layoutStandard() }
	}

	private func layoutImmersive(_ budget: LivePortraitHeaderBudget) {
		typealias B = LivePortraitHeaderBudget
		let height = rowHeight
		back.frame = CGRect(x: 0, y: (height - B.controlSide) / 2, width: B.controlSide, height: B.controlSide)
		let start = back.frame.maxX + B.interitemSpacing
		let chip = quality.isHidden ? CGSize.zero : quality.intrinsicContentSize
		quality.frame = CGRect(x: bounds.width - chip.width, y: (height - chip.height) / 2,
							   width: chip.width, height: chip.height)
		let limit = quality.frame.minX - (quality.isHidden ? 0 : B.interitemSpacing)
		let trailing = follow.isHidden ? B.pillTrailingPaddingWithoutFollow : B.pillTrailingPaddingWithFollow
		let space = max(0, limit - start - B.pillLeadingPadding - trailing - (follow.isHidden ? 0 : B.pillFollowSpacing))
		let avatar = B.avatarSide + B.interitemSpacing
		let followWidth = min(follow.intrinsicContentSize.width, max(0, space - avatar - 24))
		let hostWidth = min(host.intrinsicContentSize.width, max(0, space - followWidth),
							budget.containerFitsFixedControls ? avatar + budget.hostBlockWidth : space)
		host.frame = CGRect(x: start + B.pillLeadingPadding, y: 0, width: hostWidth, height: height)
		follow.frame = CGRect(x: host.frame.maxX + (follow.isHidden ? 0 : B.pillFollowSpacing), y: 0,
							  width: followWidth, height: height)
		let surfaceHeight = pillHeight
		pill.frame = CGRect(x: start, y: (height - surfaceHeight) / 2,
							width: follow.frame.maxX + trailing - start, height: surfaceHeight)
		title.frame = CGRect(x: start, y: height + 4, width: max(0, bounds.width - start), height: ceil(title.font.lineHeight))
	}

	private func layoutStandard() {
		let height = rowHeight
		let width = max(0, bounds.width - 2 * inset)
		let titleHeight = max(0, bounds.height - 2 * vertical - height - titleGap - dividerHeight)
		title.frame = CGRect(x: inset, y: vertical, width: width, height: titleHeight)
		let y = title.frame.maxY + titleGap
		var end = bounds.width - inset
		for control in [follow, fallback] as [UIView] where !control.isHidden {
			let available = max(0, end - inset - 80 - AppSpacing.m)
			let w = min(available, control.intrinsicContentSize.width)
			control.frame = CGRect(x: end - w, y: y, width: w, height: height)
			end -= w + AppSpacing.m
		}
		host.frame = CGRect(x: inset, y: y, width: min(host.intrinsicContentSize.width, max(0, end - inset)), height: height)
		divider.frame = CGRect(x: 0, y: bounds.height - dividerHeight, width: bounds.width, height: dividerHeight)
	}
}

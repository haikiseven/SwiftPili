import UIKit

@MainActor
struct BangumiDetailColumnState: @MainActor Equatable {
	struct Header: Equatable {
		let seasonID: Int
		let title: String
		let cover: String?
		let episode: String?
		let score: String?
		let ratingCount: String?
		let progress: String?
		let tags: String
		let views: String?
		let favorites: String?
		let canFollow: Bool
		let followed: Bool
		let status: BangumiFollowStatus?
		let updating: Bool
		let shareURL: URL?
		let heroComments: String?
	}

	enum Feedback: Equatable {
		case loading, failure(String), unavailable(String)
	}

	let presentation: DetailStagePresentation?
	var header: Header?
	var chapters: [VideoChapter] = []
	var chapterAid: Int?
	var chapterCid: Int?
	var seasons: [UIKitPillBar<Int>.Entry] = []
	var selector: UIKitVideoDockedEpisodeBarCell.Model?
	var canDownload = false
	var feedback: Feedback?
	var synopsis: String?
	var expanded = false
	var comments: HotCommentsCardView.Model?

	init(model: BangumiViewModel, seasonID: Int, presentation: DetailStagePresentation?,
		 loggedIn: Bool, canDownload: Bool, expanded: Bool, episodes: BangumiEpisodePageState?) {
		self.presentation = presentation
		guard let season = model.season else {
			if let error = model.error, !model.isLoading { feedback = .failure(error) }
			else { feedback = .loading }
			return
		}
		let tags = (season.areas ?? []).compactMap(\.name) + (season.styles ?? [])
		header = Header(
			seasonID: seasonID, title: season.title ?? "", cover: season.cover, episode: model.currentEpisodeTitle,
			score: season.rating?.score.flatMap(RatingBadge.text),
			ratingCount: season.rating?.count.map { "(\(FormatUtils.viewCount($0)))" },
			progress: season.newEp?.desc, tags: tags.prefix(4).joined(separator: " / "),
			views: season.stat?.views.map { FormatUtils.viewCount($0) },
			favorites: season.stat?.favorites.map { FormatUtils.viewCount($0) },
			canFollow: loggedIn, followed: model.isFollowed, status: model.followStatus,
			updating: model.isUpdatingFollow,
			shareURL: model.shareURL ?? BangumiViewModel.shareURL(seasonId: seasonID, selectedEpisodeId: model.selectedEpisodeId),
			heroComments: presentation == .hero && !model.commentsClosed ? FormatUtils.viewCount(model.commentTotal) : nil
		)
		if let episode = model.selectedEpisode,
		   let aid = episode.aid, aid > 0,
		   let cid = episode.cid, cid > 0 {
			chapterAid = aid
			chapterCid = cid
			chapters = PlayerChapterStore.shared.chapters(aid: aid, cid: cid)
		}
		if let briefs = season.seasons, briefs.count > 1 {
			seasons = briefs.map { brief in
				let title = brief.seasonTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
				return .init(id: brief.seasonId, title: title.isEmpty
					? String(format: String(localized: "Season %lld"), brief.seasonId) : title)
			}
		}
		selector = episodes?.selector
		self.canDownload = episodes != nil && canDownload
		if model.allEpisodes.isEmpty, let error = model.error { feedback = .unavailable(error) }
		if let text = season.evaluate, !text.isEmpty { synopsis = text }
		self.expanded = expanded
		if presentation == nil, !model.commentsClosed {
			let previews = model.hotCommentPreviews
			comments = .init(comments: previews, total: model.commentTotal,
							 isLoading: previews.isEmpty && model.isLoadingComments)
		}
	}
}

@MainActor
struct BangumiDetailColumn {
	struct Viewport: Equatable {
		let playerAreaHeight: CGFloat
		let geometry: DetailStageLayout.Geometry
		let restingHeight: CGFloat
		let bottomSafeArea: CGFloat
		let commentsPresented: Bool
		var compactPlayerInsets: UIEdgeInsets = .zero
		var usesCoverSideRail: Bool = false
	}

	struct Layout: Equatable {
		let top: CGFloat
		let bottom: CGFloat
		let inset: CGFloat
	}

	struct Actions {
		let onOffset: (CGFloat) -> Void
		let onHeroHeight: (CGFloat) -> Void
		let onSeason: (Int) -> Void
		let onEpisodes: () -> Void
		let onDownload: () -> Void
		let onComments: () -> Void
		let onRetry: () -> Void
		let onToggleSynopsis: () -> Void
		let onFollow: () -> Void
		let onStatus: (BangumiFollowStatus) -> Void
		let onUnfollow: () -> Void
		var onSelectChapter: ((VideoChapter) -> Void)? = nil
	}

	let state: BangumiDetailColumnState
	let viewport: Viewport
	let actions: Actions
	let target: PlayerViewportTarget
	let mode: VideoDetailSurfaceView.Mode
	let navigation: PlayerDetailInlineNavigationOverlay

	final class Host: UIViewController {
		let container = BangumiDetailContainerView()
		private weak var target: PlayerViewportTarget?
		private var viewport: PlayerViewportController?

		convenience init(style: UIUserInterfaceStyle) {
			self.init()
			container.overrideUserInterfaceStyle = style
		}

		override func loadView() { view = container }

		func update(_ state: BangumiDetailColumnState, viewport: Viewport, actions: Actions,
					target: PlayerViewportTarget, mode: VideoDetailSurfaceView.Mode,
					navigation: PlayerDetailInlineNavigationOverlay, style: UIUserInterfaceStyle,
					cinematic: Bool, reduced: Bool, animated: Bool, duration: TimeInterval) {
			loadViewIfNeeded()
			install(target, mode: mode)
			container.updateSlot(navigation, mode: mode, duration: duration)
			container.overrideUserInterfaceStyle = style
			container.tintColor = AccentStore.shared.contentTint.map { UIColor($0) }
			container.update(state, viewport: viewport, actions: actions, cinematic: cinematic,
							 reduced: reduced, animated: animated)
		}

		func dismantle() {
			removeViewport()
			container.detach()
		}

		func install(_ target: PlayerViewportTarget, mode: VideoDetailSurfaceView.Mode) {
			if self.target !== target || mode != .live { removeViewport() }
			guard mode == .live, viewport == nil else { return }
			let viewport = PlayerViewportController()
			addChild(viewport)
			viewport.view.frame = container.slot.bounds
			viewport.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
			container.slot.insertSubview(viewport.view, belowSubview: container.placeholder)
			viewport.didMove(toParent: self)
			self.viewport = viewport
			self.target = target
			target.controller = viewport
		}

		func removeViewport() {
			guard let viewport else { return }
			viewport.willMove(toParent: nil)
			if target?.controller === viewport { target?.controller = nil }
			viewport.viewIfLoaded?.removeFromSuperview()
			viewport.removeFromParent()
			self.viewport = nil
			target = nil
		}
	}
}

@MainActor
final class BangumiDetailContainerView: UIView {
	let slot = UIView()
	let placeholder = VideoDetailSurfaceView(frame: .zero)
	private let probe = InlineSlotProbeView(cornerRadius: 0)
	private let navigation = PlayerDetailNavigationView()
	private var slotHeight: CGFloat?
	private var wideFrame: CGRect?
	private var compactPlayerInsets: UIEdgeInsets = .zero
	private var usesCoverSideRail = false
	private let column = BangumiDetailColumnView()
	private let actionRail = BangumiActionBarView()
	private var placement: Placement = .compact(top: 0)

	private enum Placement: Equatable {
		case compact(top: CGFloat)
		case wide(leading: CGFloat, width: CGFloat)
	}

	override init(frame: CGRect) {
		super.init(frame: frame)
		column.clipsToBounds = true
		addSubview(column)
		actionRail.setAxis(.vertical)
		actionRail.isHidden = true
		addSubview(actionRail)
		slot.isHidden = true
		addSubview(slot)
		for layer in [probe, placeholder] as [UIView] {
			layer.frame = slot.bounds
			layer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
			slot.addSubview(layer)
		}
		addSubview(navigation)
		navigation.isHidden = true
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func updateSlot(_ input: PlayerDetailInlineNavigationOverlay, mode: VideoDetailSurfaceView.Mode,
					duration: TimeInterval) {
		slotHeight = input.scrimHeight
		slot.isHidden = false
		slot.isUserInteractionEnabled = mode == .live
		slot.accessibilityElementsHidden = mode != .live
		probe.cornerRadius = input.cornerRadius
		probe.scheduleGeometryReport()
		placeholder.apply(mode, radius: input.cornerRadius, duration: duration)
		navigation.bind(input)
		setNeedsLayout()
	}

	func update(_ state: BangumiDetailColumnState, viewport: BangumiDetailColumn.Viewport,
				actions: BangumiDetailColumn.Actions, cinematic: Bool, reduced: Bool, animated: Bool) {
		let bottom = viewport.bottomSafeArea + 24
		let layout: BangumiDetailColumn.Layout
		let next: Placement
		if let presentation = state.presentation {
			let geometry = viewport.geometry
			wideFrame = CGRect(origin: CGPoint(x: geometry.playerOriginX,
											   y: DetailStageLayout.topMargin(for: presentation)),
							   size: geometry.playerSize)
			next = .wide(leading: geometry.columnOriginX, width: geometry.columnWidth)
			// Wide content scrolls behind the player; hero needs room to reach the stage threshold.
			layout = .init(
				top: DetailStageLayout.contentTopInset(playerHeight: geometry.playerSize.height, presentation: presentation),
				bottom: bottom + (presentation == .hero ? viewport.restingHeight * 0.35 : 0),
				inset: presentation == .hero ? geometry.playerOriginX - geometry.columnOriginX : 4
			)
		} else {
			next = .compact(top: viewport.playerAreaHeight)
			wideFrame = nil
			layout = .init(top: DetailPlayerGeometry.contentTopGap, bottom: bottom, inset: 16)
		}
		if placement != next || compactPlayerInsets != viewport.compactPlayerInsets
			|| usesCoverSideRail != viewport.usesCoverSideRail {
			placement = next
			compactPlayerInsets = viewport.compactPlayerInsets
			usesCoverSideRail = viewport.usesCoverSideRail
			setNeedsLayout()
		}
		let covered = state.presentation == nil && viewport.commentsPresented
		column.isUserInteractionEnabled = !covered
		column.accessibilityElementsHidden = covered
		let wantsRail = viewport.usesCoverSideRail && state.presentation == nil && !covered && state.header != nil
		if wantsRail {
			actionRail.configure(
				header: state.header,
				hasEpisodes: state.selector != nil,
				canDownload: state.canDownload,
				wide: false,
				actions: actions
			)
		} else {
			actionRail.reset()
		}
		let showRail = wantsRail && actionRail.hasVisibleButtons
		actionRail.isHidden = !showRail
		actionRail.isUserInteractionEnabled = showRail
		actionRail.accessibilityElementsHidden = !showRail
		isUserInteractionEnabled = !covered || slotHeight != nil
		accessibilityElementsHidden = covered && slotHeight == nil
		column.update(state, layout: layout, actions: actions, cinematic: cinematic, reduced: reduced,
					  animated: animated, hidesInlineActions: viewport.usesCoverSideRail && state.presentation == nil)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		if let slotHeight {
			var frame = wideFrame ?? CGRect(
				x: compactPlayerInsets.left,
				y: 0,
				width: max(0, bounds.width - compactPlayerInsets.left - compactPlayerInsets.right),
				height: slotHeight
			)
			if wideFrame != nil, effectiveUserInterfaceLayoutDirection == .rightToLeft {
				frame.origin.x = bounds.width - frame.maxX
			}
			slot.frame = frame
			navigation.frame = frame
		}
		switch placement {
		case .compact(let top):
			let y = min(bounds.height, max(0, top))
			let sideInsets = usesCoverSideRail ? compactPlayerInsets : .zero
			let left = max(0, sideInsets.left)
			let right = max(0, sideInsets.right)
			column.frame = CGRect(x: bounds.minX + left, y: bounds.minY + y,
								  width: max(0, bounds.width - left - right), height: bounds.height - y)
			if usesCoverSideRail {
				actionRail.frame = DuoCoverActionRailView.railFrame(in: self, safeArea: playerSafeInsets)
			}
		case .wide(let leading, let width):
			let columnWidth = min(bounds.width, max(0, width))
			let x = effectiveUserInterfaceLayoutDirection == .rightToLeft
				? bounds.maxX - leading - columnWidth : bounds.minX + leading
			column.frame = CGRect(x: x, y: bounds.minY, width: columnWidth,
								  height: bounds.height)
		}
	}

	override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
		super.point(inside: point, with: event) &&
			((column.isUserInteractionEnabled && column.frame.contains(point)) ||
			 (!actionRail.isHidden && actionRail.isUserInteractionEnabled && actionRail.frame.contains(point)) ||
			 (!slot.isHidden && slot.frame.contains(point)))
	}

	func detach() {
		navigation.detach()
		placeholder.reset()
		probe.removeFromSuperview()
		actionRail.reset()
		actionRail.isHidden = true
		isUserInteractionEnabled = false
		accessibilityElementsHidden = true
		column.detach()
	}
}

@MainActor
final class BangumiDetailColumnView: UIView, UIScrollViewDelegate, UIContextMenuInteractionDelegate {
	private let scrollClipView = UIView()
	private let scroll = UIScrollView()
	private let topScrimLayer = CAGradientLayer()
	private let header = BangumiDetailColumnHeader()
	private let actionBar = BangumiActionBarView()
	private let chaptersRail = VideoChaptersRailView()
	private let seasonTitle = UILabel()
	private let seasons = PillBarView<Int>()
	private let episodes = BangumiEpisodePageRow()
	private let spinner = UIActivityIndicatorView(style: .medium)
	private let feedback = UIContentUnavailableView(configuration: UIContentUnavailableConfiguration.empty())
	private let synopsisTitle = UILabel()
	private let summary = UILabel()
	private let toggle = UIButton(type: .system)
	private let comments = HotCommentsCardView()
	private var state: BangumiDetailColumnState?
	private var metrics: BangumiDetailColumn.Layout?
	private var actions: BangumiDetailColumn.Actions?
	private var accent: UIColor?
	private var hidesInlineActions = false
	private var hasTranslucentBackdrop = false
	private var isScrolledPastTop = false
	private var reportedHeight: CGFloat = 0
	private var applyingLayout = false
	// Row heights only depend on these inputs; offset and geometry animations relayout far more often.
	private var measuredFor: (state: BangumiDetailColumnState, width: CGFloat, category: UIContentSizeCategory,
							  sizeClass: UIUserInterfaceSizeClass)?
	private var measured: [ObjectIdentifier: CGSize] = [:]

	override init(frame: CGRect) {
		super.init(frame: frame)
		scrollClipView.clipsToBounds = true
		scrollClipView.backgroundColor = .clear
		addSubview(scrollClipView)
		scroll.contentInsetAdjustmentBehavior = .never
		scroll.delegate = self
		scrollClipView.addSubview(scroll)
		for row in [header, actionBar, chaptersRail, seasonTitle, seasons, episodes, spinner, feedback, synopsisTitle, summary, toggle, comments] as [UIView] {
			scroll.addSubview(row)
		}
		topScrimLayer.startPoint = CGPoint(x: 0.5, y: 0)
		topScrimLayer.endPoint = CGPoint(x: 0.5, y: 1)
		topScrimLayer.isHidden = true
		layer.addSublayer(topScrimLayer)
		updateTopScrimColors()
		seasonTitle.accessibilityTraits.insert(.header)
		synopsisTitle.accessibilityTraits.insert(.header)
		synopsisTitle.text = String(localized: "Synopsis")
		summary.textColor = .secondaryLabel
		summary.accessibilityIdentifier = "bangumi.synopsis"
		summary.isUserInteractionEnabled = true
		summary.addInteraction(UIContextMenuInteraction(delegate: self))
		toggle.accessibilityIdentifier = "bangumi.toggleSynopsis"
		toggle.addAction(UIAction { [weak self] _ in
			guard let self, self.state?.synopsis != nil else { return }
			self.actions?.onToggleSynopsis()
		}, for: .touchUpInside)
		registerForTraitChanges([
			UITraitPreferredContentSizeCategory.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitUserInterfaceStyle.self,
			UITraitLegibilityWeight.self,
		]) { (view: BangumiDetailColumnView, _) in
			view.updateTopScrimColors()
			view.configureRows()
			view.setNeedsLayout()
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func update(_ next: BangumiDetailColumnState, layout: BangumiDetailColumn.Layout,
				actions: BangumiDetailColumn.Actions, cinematic: Bool, reduced: Bool, animated: Bool,
				hidesInlineActions: Bool = false) {
		self.actions = actions
		header.actions = actions
		actionBar.actions = actions
		header.configure(next.header, hero: next.presentation == .hero, cinematic: cinematic, reduced: reduced)
		let color = UIColor.biliAccent
		let backdropChanged = hasTranslucentBackdrop != cinematic
		hasTranslucentBackdrop = cinematic
		guard state != next || metrics != layout || accent != color || self.hidesInlineActions != hidesInlineActions || backdropChanged else { return }
		accent = color
		self.hidesInlineActions = hidesInlineActions
		let changedMode = state?.presentation != next.presentation
		let animateSummary = animated && window != nil && state?.synopsis == next.synopsis
			&& state?.expanded != next.expanded && !changedMode
		state = next
		metrics = layout
		if changedMode { reportedHeight = 0 }
		applyingLayout = true
		defer { applyingLayout = false }
		let wide = next.presentation != nil
		scroll.alwaysBounceVertical = wide
		scroll.showsVerticalScrollIndicator = !wide
		let insets = UIEdgeInsets(top: layout.top, left: 0, bottom: layout.bottom, right: 0)
		if insets != scroll.contentInset || changedMode {
			let distance = changedMode ? 0 : scroll.contentOffset.y + scroll.contentInset.top
			scroll.contentInset = insets
			scroll.contentOffset.y = distance - layout.top
		}
		configureRows()
		setNeedsLayout()
		if animateSummary {
			UIView.animate(withDuration: 0.22, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
				self.layoutIfNeeded()
			}
		}
	}

	private func configureRows() {
		guard let state, let metrics else { return }
		header.isHidden = state.header == nil
		let showsUnifiedBar = state.header != nil && state.presentation != .hero && !hidesInlineActions
		if showsUnifiedBar {
			actionBar.configure(
				header: state.header,
				hasEpisodes: state.selector != nil,
				canDownload: state.canDownload,
				wide: state.presentation != nil,
				actions: actions
			)
		} else {
			actionBar.reset()
		}
		actionBar.isHidden = !showsUnifiedBar || !actionBar.hasVisibleButtons
		chaptersRail.isHidden = state.chapters.isEmpty
		if !state.chapters.isEmpty {
			let aid = state.chapterAid
			let cid = state.chapterCid
			chaptersRail.configure(
				chapters: state.chapters,
				horizontalInset: metrics.inset,
				accent: .biliAccent,
				isPlaybackOwner: {
					let player = PlayerViewModel.shared
					return player.mode == .vod && player.currentAid == aid && player.currentCid == cid
				},
				onSelect: { [weak self] chapter in
					self?.actions?.onSelectChapter?(chapter)
				}
			)
		} else {
			chaptersRail.reset()
		}
		seasonTitle.isHidden = state.seasons.isEmpty
		seasons.isHidden = state.seasons.isEmpty
		if !state.seasons.isEmpty {
			let title = NSMutableAttributedString(string: String(localized: "Seasons"), attributes: [
				.font: UIKitFeedFont.font(for: .sectionTitle, weight: .semibold, traitCollection: traitCollection)])
			title.append(NSAttributedString(string: "  \(state.seasons.count)", attributes: [
				.font: UIKitFeedFont.font(for: .messageMeta, weight: .medium, traitCollection: traitCollection),
				.foregroundColor: UIColor.secondaryLabel]))
			seasonTitle.attributedText = title
			seasons.configure(entries: state.seasons, selection: state.header?.seasonID, horizontalInset: metrics.inset) { [weak self] id in
				guard let self, self.state?.seasons.contains(where: { $0.id == id }) == true else { return }
				self.actions?.onSeason(id)
			}
		}
		episodes.isHidden = state.selector == nil
		if let selector = state.selector {
			let inlineDownload = state.presentation == .hero && state.canDownload
			episodes.configure(model: selector, onBatchDownload: inlineDownload ? { [weak self] in
				self?.actions?.onDownload()
			} : nil) { [weak self] in self?.actions?.onEpisodes() }
		} else { episodes.reset() }

		if state.feedback != .loading { spinner.stopAnimating() }
		feedback.isHidden = true
		switch state.feedback {
		case .loading: if !spinner.isAnimating { spinner.startAnimating() }
		case .failure(let message), .unavailable(let message):
			var config = UIContentUnavailableConfiguration.empty()
			config.image = UIImage(systemName: "exclamationmark.triangle")
			config.secondaryText = message
			if case .failure = state.feedback {
				config.text = String(localized: "Couldn't Load")
				config.button = .filled()
				config.button.title = String(localized: "Retry")
				config.button.baseBackgroundColor = .biliAccent
				config.buttonProperties.primaryAction = UIAction { [weak self] _ in
					guard let self, case .failure = self.state?.feedback else { return }
					self.actions?.onRetry()
				}
			} else { config.text = String(localized: "Unavailable") }
			feedback.configuration = config
			feedback.isHidden = false
		case nil: break
		}

		for view in [synopsisTitle, summary, toggle] as [UIView] { view.isHidden = state.synopsis == nil }
		if let text = state.synopsis {
			synopsisTitle.font = UIKitFeedFont.font(for: .sectionTitle, weight: .semibold, traitCollection: traitCollection)
			summary.font = UIKitFeedFont.font(for: .screenSummary, traitCollection: traitCollection)
			summary.text = text
			summary.numberOfLines = state.expanded ? 0 : 3
			var config = UIButton.Configuration.plain()
			config.title = state.expanded ? String(localized: "Show Less") : String(localized: "Show More")
			let font = UIKitFeedFont.font(for: .controlLabel, traitCollection: traitCollection)
			config.titleTextAttributesTransformer = .init { incoming in
				var result = incoming
				result.font = font
				return result
			}
			config.image = UIImage(systemName: state.expanded ? "chevron.up" : "chevron.down",
								   withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption2, scale: .small))
			config.imagePlacement = .trailing
			config.imagePadding = 3
			config.contentInsets = .zero
			config.baseForegroundColor = .biliAccent
			toggle.configuration = config
		}
		comments.isHidden = state.comments == nil
		if let model = state.comments {
			comments.configure(model: model) { [weak self] in self?.actions?.onComments() }
		} else { comments.reset() }
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		guard let state, let metrics, bounds.width > 0 else { return }
		let wasApplying = applyingLayout
		applyingLayout = true
		defer { applyingLayout = wasApplying }
		let clipTop: CGFloat
		if let presentation = state.presentation {
			let gap = DetailStageLayout.contentGap(for: presentation)
			clipTop = max(0, min(bounds.height, metrics.top - gap))
			let scrimFrame = CGRect(x: 0, y: clipTop, width: bounds.width, height: gap)
			if topScrimLayer.frame != scrimFrame {
				CATransaction.begin()
				CATransaction.setDisableActions(true)
				topScrimLayer.frame = scrimFrame
				CATransaction.commit()
			}
		} else {
			clipTop = 0
		}
		scrollClipView.frame = CGRect(x: 0, y: clipTop, width: bounds.width, height: max(0, bounds.height - clipTop))
		scroll.frame = CGRect(x: 0, y: -clipTop, width: bounds.width, height: bounds.height)
		updateTopScrimVisibility(force: true)

		let width = max(1, bounds.width - 2 * metrics.inset)
		let size = CGSize(width: width, height: .greatestFiniteMagnitude)
		let category = traitCollection.preferredContentSizeCategory
		let sizeClass = traitCollection.horizontalSizeClass
		let reusable = measuredFor.map {
			$0.state == state && $0.width == width && $0.category == category && $0.sizeClass == sizeClass
		} ?? false
		if !reusable {
			measured.removeAll()
			measuredFor = (state, width, category, sizeClass)
		}
		func measure(_ row: UIView, _ fit: () -> CGSize) -> CGSize {
			if let cached = measured[ObjectIdentifier(row)] { return cached }
			let result = fit()
			measured[ObjectIdentifier(row)] = result
			return result
		}
		func fitting(_ row: UIView) -> CGFloat { measure(row) { row.sizeThatFits(size) }.height }
		var y: CGFloat = 0
		func place(_ row: UIView, height: CGFloat? = nil, minimum: CGFloat = 0, spacing: CGFloat = 18, fullWidth: Bool = false) {
			if y > 0 { y += spacing }
			let h = height ?? measure(row) {
				row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
					withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
			}.height
			row.frame = CGRect(x: fullWidth ? 0 : metrics.inset, y: y,
							   width: fullWidth ? bounds.width : width, height: max(minimum, ceil(h)))
			y = row.frame.maxY
		}
		if state.header != nil {
			place(header)
			if state.presentation == .hero { reportHeroHeight(header.bounds.height) }
		}
		if !actionBar.isHidden {
			place(actionBar, height: actionBar.sizeThatFits(size).height, spacing: 12)
		}
		if !state.chapters.isEmpty {
			let railHeight = measure(chaptersRail) {
				chaptersRail.sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude))
			}.height
			place(chaptersRail, height: railHeight, spacing: 14, fullWidth: true)
		}
		if !state.seasons.isEmpty {
			place(seasonTitle, height: fitting(seasonTitle))
			place(seasons, height: seasons.intrinsicBarHeight(for: .filterChip, verticalInset: 2), spacing: 6, fullWidth: true)
		}
		if state.selector != nil { place(episodes, height: fitting(episodes)) }
		if state.feedback == .loading {
			spinner.sizeToFit()
			spinner.frame.origin = CGPoint(x: (bounds.width - spinner.bounds.width) / 2, y: 60)
			y = spinner.frame.maxY
		} else if state.feedback != nil {
			if state.header == nil { y = 24 }
			place(feedback, minimum: state.header == nil ? 220 : 160, spacing: state.header == nil ? 0 : 18)
		}
		if state.synopsis != nil {
			place(synopsisTitle, height: fitting(synopsisTitle))
			place(summary, height: fitting(summary), spacing: 6)
			let buttonSize = measure(toggle) { toggle.sizeThatFits(size) }
			place(toggle, height: buttonSize.height, spacing: 6)
			toggle.frame.size.width = min(width, ceil(buttonSize.width))
		}
		if state.comments != nil { place(comments) }
		scroll.contentSize = CGSize(width: bounds.width, height: y)
	}

	private func reportHeroHeight(_ height: CGFloat) {
		guard height > 0, abs(height - reportedHeight) >= 1 else { return }
		Task { @MainActor [weak self] in
			guard let self, self.state?.presentation == .hero, self.state?.header != nil,
				  abs(self.header.bounds.height - height) < 1, abs(self.reportedHeight - height) >= 1 else { return }
			self.reportedHeight = height
			self.actions?.onHeroHeight(height)
		}
	}

	private func updateTopScrimColors() {
		let bg = UIColor.systemBackground.resolvedColor(with: traitCollection)
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		topScrimLayer.colors = [bg.cgColor, bg.withAlphaComponent(0).cgColor]
		CATransaction.commit()
	}

	private func updateTopScrimVisibility(force: Bool) {
		let scrolled = scroll.contentOffset.y > -scroll.contentInset.top + 0.5
		guard force || scrolled != isScrolledPastTop else { return }
		isScrolledPastTop = scrolled
		let shouldShow = state?.presentation != nil && !hasTranslucentBackdrop && scrolled
		if topScrimLayer.isHidden == shouldShow {
			CATransaction.begin()
			CATransaction.setDisableActions(true)
			topScrimLayer.isHidden = !shouldShow
			CATransaction.commit()
		}
	}

	func scrollViewDidScroll(_ scrollView: UIScrollView) {
		updateTopScrimVisibility(force: false)
		guard !applyingLayout, state?.presentation != nil else { return }
		actions?.onOffset(scrollView.contentOffset.y + scrollView.contentInset.top)
	}

	func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		configurationForMenuAtLocation location: CGPoint
	) -> UIContextMenuConfiguration? {
		guard let synopsis = state?.synopsis, !synopsis.isEmpty else { return nil }
		return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
			guard let self else { return nil }
			return UIMenu(children: TextCopyMenu.actions(text: synopsis, sourceView: self.summary))
		}
	}

	func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration
	) -> UITargetedPreview? {
		TextContextMenuPreview.makePreview(for: summary)
	}

	func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration
	) -> UITargetedPreview? {
		TextContextMenuPreview.makePreview(for: summary)
	}

	func detach() {
		actions = nil
		state = nil
		measuredFor = nil
		measured.removeAll()
		scroll.delegate = nil
		header.actions = nil
		header.configure(nil, hero: false, cinematic: false, reduced: false)
		actionBar.reset()
		actionBar.isHidden = true
		chaptersRail.reset()
		chaptersRail.isHidden = true
		episodes.reset()
		comments.reset()
		spinner.stopAnimating()
	}
}

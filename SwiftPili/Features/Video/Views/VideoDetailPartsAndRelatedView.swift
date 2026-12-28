import UIKit

enum VideoDetailLayoutMetrics {
	/// Keep a compact player and its controls together when a vertical fold
	/// leaves too little space for the two-column stage. Hosts retain their
	/// own vertical safe area and their existing player session.
	static func singlePane(bounds: CGRect, safeArea: UIEdgeInsets, division: CGRect?,
						   regular: Bool, rtl: Bool, folding: Bool = false) -> CGRect? {
		guard let division, division.height > division.width else { return nil }
		let safe = bounds.inset(by: safeArea)
		guard safe.intersects(division),
			  dividedStage(bounds: bounds, safeArea: safeArea, division: division,
						   regularWidth: regular, rtl: rtl, folding: folding) == nil else { return nil }
		let left = floor(division.minX - safe.minX)
		let right = floor(safe.maxX - division.maxX)
		guard max(left, right) > 0 else { return nil }
		let useLeft = left == right ? !rtl : left > right
		return CGRect(x: useLeft ? safe.minX : safe.maxX - right, y: bounds.minY,
					  width: max(left, right), height: bounds.height)
	}

	@MainActor
	static func singlePane(in view: UIView, division: CGRect?) -> CGRect? {
		singlePane(bounds: view.bounds, safeArea: view.safeAreaInsets, division: division,
				   regular: view.traitCollection.horizontalSizeClass == .regular,
				   rtl: view.effectiveUserInterfaceLayoutDirection == .rightToLeft, folding: view.usesFoldingDetailLayout)
	}

	struct Canvas: Equatable {
		let leading: CGFloat
		let trailing: CGFloat
		let top: CGFloat
		let bottom: CGFloat
		let safeLeft: CGFloat
		let safeRight: CGFloat
		let singlePane: CGRect?
		let folding: Bool
		let panelClearance: CGFloat

		init(safeArea: UIEdgeInsets = .zero, rtl: Bool = false, singlePane: CGRect? = nil, folding: Bool = false,
			 panelClearance: CGFloat = 0) {
			self.panelClearance = panelClearance
			self.folding = folding
			self.singlePane = singlePane
			safeLeft = max(0, safeArea.left)
			safeRight = max(0, safeArea.right)
			leading = folding ? 0 : (rtl ? safeArea.right : safeArea.left)
			trailing = folding ? 0 : (rtl ? safeArea.left : safeArea.right)
			top = safeArea.top
			bottom = safeArea.bottom
		}

		func coverPlayerInsets(bleedRatio: Double) -> UIEdgeInsets {
			guard folding, singlePane == nil else { return .zero }
			return PlayerPlaybackPreferences.duoCoverHorizontalInsets(
				safeArea: UIEdgeInsets(top: 0, left: safeLeft, bottom: 0, right: safeRight),
				bleedRatio: bleedRatio
			)
		}

		func usesCoverSideRail(mode: DuoCoverPlayerMode) -> Bool {
			folding && singlePane == nil && mode == .sideRail && (safeLeft > 0 || safeRight > 0)
		}

		static let minimumPanelHeight: CGFloat = 184

		/// Keep the regular Hero/Stage proportions within the same safe area as the comment panel.
		@MainActor
		func geometry(for controller: DetailStageController, width: CGFloat, height: CGFloat) -> DetailStageLayout.Geometry {
			var layout = controller.geometry(containerWidth: max(0, width - leading - trailing),
											 containerHeight: max(0, height - top - bottom), folding: folding)
			layout.playerOriginX += leading
			layout.columnOriginX += leading
			return layout
		}
	}

	/// Exists only while the two usable panes constrain playback. The user's
	/// Hero/Stage choice remains on the controller for the full canvas.
	struct DividedViewport: Equatable {
		let geometry: DetailStageLayout.Geometry

		@MainActor
		init?(view: UIView, division: CGRect?) {
			self.init(bounds: view.bounds, safeArea: view.safeAreaInsets,
					  division: division,
					  regularWidth: view.traitCollection.horizontalSizeClass == .regular,
					  rtl: view.effectiveUserInterfaceLayoutDirection == .rightToLeft, folding: view.usesFoldingDetailLayout)
		}

		init?(bounds: CGRect, safeArea: UIEdgeInsets, division: CGRect?, regularWidth: Bool, rtl: Bool, folding: Bool = false) {
			guard let stage = VideoDetailLayoutMetrics.dividedStage(
				bounds: bounds, safeArea: safeArea, division: division, regularWidth: regularWidth, rtl: rtl, folding: folding
			) else { return nil }
			geometry = stage
		}
	}

	/// Keep both the player and the comment panel inside their own usable pane.
	static func dividedStage(bounds: CGRect, safeArea: UIEdgeInsets, division: CGRect?,
							 regularWidth: Bool, rtl: Bool, folding: Bool = false) -> DetailStageLayout.Geometry? {
		guard regularWidth, let division, division.height > division.width,
			  bounds.width.isFinite, bounds.height.isFinite, bounds.intersects(division) else { return nil }
		let margin = DetailStageLayout.outerMargin
		let leading = folding ? DetailStageLayout.foldingMargin : (rtl ? safeArea.right : safeArea.left) + margin
		let trailing = folding ? DetailStageLayout.foldingMargin : (rtl ? safeArea.left : safeArea.right) + margin
		let near = rtl ? bounds.maxX - division.maxX : division.minX - bounds.minX
		let far = rtl ? division.minX - bounds.minX : bounds.maxX - division.maxX
		let gutter = folding ? 0 : DetailStageLayout.columnGap / 2
		let primary = floor(near - leading - gutter)
		let panel = min(DetailStageLayout.panelMaximumWidth, floor(far - trailing - gutter))
		let height = bounds.height - safeArea.top - safeArea.bottom
		// On a fold the two columns are constrained by the physical panes. A
		// phone-width comment list is preferable to spanning an active crease.
		guard primary >= 320, panel >= 320, height >= 360 else { return nil }
		let player = DetailStageLayout.videoBox(availableWidth: primary,
												heightCap: height * DetailStageLayout.stageHeightFraction)
		return .init(playerSize: player, playerOriginX: leading + floor((primary - player.width) / 2),
					 columnWidth: primary, columnOriginX: leading, panelWidth: panel)
	}

	/// Top/bottom half-screen split when the device is folded horizontally (hover/flex mode).
	struct HoverSplit: Equatable {
		let playerHeight: CGFloat
		let contentStartOffset: CGFloat
		init?(bounds: CGRect, safeArea: UIEdgeInsets, division: CGRect?) {
			let safe = bounds.inset(by: safeArea)
			guard let panes = DetailSplitPolicy.horizontalPanes(in: safe, division: division, minimumHeight: 180)
			else { return nil }
			playerHeight = floor(panes.primary.height)
			contentStartOffset = ceil(panes.companion.minY - safe.minY)
		}
	}

	// A vertical status bar can report an empty or full-height frame during
	// rotation. Reserve its two control rows only in the affected corner.
	static func panelClearance(bounds: CGRect, rtl: Bool, trailingBar: Bool, regions: [CGRect]) -> CGFloat {
		guard !bounds.isEmpty else { return 0 }
		let fallback: CGFloat = trailingBar ? 112 : 0
		return regions.reduce(fallback) { inset, region in
			let local = region.intersection(bounds)
			guard !local.isNull, !local.isEmpty, local.maxY < bounds.midY,
				  rtl ? local.maxX <= bounds.midX : local.minX >= bounds.midX else { return inset }
			return max(inset, local.maxY - bounds.minY + 8)
		}
	}

	@MainActor
	static func panelClearance(in host: UIView) -> CGFloat {
		guard host.usesFoldingDetailLayout, let window = host.window else { return 0 }
		let rtl = host.effectiveUserInterfaceLayoutDirection == .rightToLeft
		let statusHidden = DuoAdaptiveStatusBarController.shared.isHidingStatusBar(for: host)
			|| window.windowScene?.statusBarManager?.isStatusBarHidden == true
		var regions: [CGRect] = []
		var trailingBar = false
		#if canImport(UIKit, _version: 9127.0.85)
		if #available(iOS 27.1, *) {
			let edge = window.traitCollection.verticalBarEdge
			let sameDirection = window.effectiveUserInterfaceLayoutDirection == host.effectiveUserInterfaceLayoutDirection
			trailingBar = edge == (sameDirection ? .trailing : .leading)
			regions = host.reservedRegions(kind: .occlusion).filter(\.isActive).map(\.frame)
		}
		#endif
		if !statusHidden, let scene = window.windowScene, let frame = scene.statusBarManager?.statusBarFrame {
			regions.append(host.convert(frame, from: scene.coordinateSpace))
		}
		let side = rtl ? window.safeAreaInsets.left : window.safeAreaInsets.right
		let reservesStatusBar = !statusHidden && (trailingBar || side > 0)
		return panelClearance(bounds: host.bounds, rtl: rtl, trailingBar: reservesStatusBar, regions: regions)
	}

	// Keep only the top of the companion panel below the vertical status controls.
	@MainActor
	static func positionPanel(
		_ panel: UIView, in host: UIView, top: NSLayoutConstraint,
		trailing: NSLayoutConstraint, bottom: NSLayoutConstraint
	) {
		let folding = host.usesFoldingDetailLayout
		let side = host.effectiveUserInterfaceLayoutDirection == .rightToLeft
			? host.safeAreaInsets.left : host.safeAreaInsets.right
		let margin = folding ? DetailStageLayout.foldingMargin : DetailStageLayout.outerMargin
		let x = (folding ? side : 0) - margin
		let y = folding ? max(margin, panelClearance(in: host) - host.safeAreaInsets.top) : margin
		// Extend only the background past the safe area. The composer keeps its own clearance.
		let bottomOffset = (folding ? host.safeAreaInsets.bottom : 0) - margin
		let radius = folding ? DetailStageLayout.playerCornerRadius : DetailStageLayout.panelCornerRadius
		if panel.layer.cornerRadius != radius { panel.layer.cornerRadius = radius }
		if bottom.constant != bottomOffset { bottom.constant = bottomOffset }
		// Keep sorting controls reachable even with the keyboard docked.
		let priority = UILayoutPriority(folding ? 999.75 : 999)
		if top.priority != priority { top.priority = priority }
		if trailing.constant != x { trailing.constant = x }
		if top.constant != y { top.constant = y }
	}

	static let compactCapsuleMinimumWidth: CGFloat = 600
	static let phoneShelfCardWidth: CGFloat = 220
	static let wideHeaderSingleRowWidth: CGFloat = 560
	static let cinematicTextInset: CGFloat = 4
	static let shelfCardWidth: CGFloat = 280
	static let panelComposerClearance: CGFloat = 84
	static let contentBottomPadding: CGFloat = 24
}

// The column occupies the whole stage on phones but must leave the side panel
// and the outer margins available to sibling views on wide screens.
private final class VideoDetailColumnContainer: UIView {
	override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
		let hit = super.hitTest(point, with: event)
		return hit === self ? nil : hit
	}
}

final class VideoDetailColumnController: UIViewController {
	struct Layout {
		let presentation: DetailStagePresentation?
		let topInset: CGFloat
		let fadeTopInset: CGFloat
		let horizontalInset: CGFloat
		let bottomSpacer: CGFloat
		let usesCoverSideRail: Bool
		private let leading: CGFloat
		private let trailing: CGFloat
		private let width: CGFloat?
		private let top: CGFloat

		init(compactTop: CGFloat, expandedInset: CGFloat, visibleInset: CGFloat, bottomInset: CGFloat,
			 hasPlaylist: Bool, compactSideInsets: UIEdgeInsets = .zero, usesCoverSideRail: Bool = false) {
			presentation = nil
			leading = max(0, compactSideInsets.left)
			trailing = max(0, compactSideInsets.right)
			width = nil
			top = compactTop
			topInset = expandedInset
			fadeTopInset = visibleInset
			horizontalInset = 16
			bottomSpacer = Self.spacer(bottomInset, hasPlaylist: hasPlaylist)
			self.usesCoverSideRail = usesCoverSideRail
		}

		init(presentation: DetailStagePresentation, geometry: DetailStageLayout.Geometry,
			 containerHeight: CGFloat, bottomInset: CGFloat, hasPlaylist: Bool) {
			self.presentation = presentation
			leading = geometry.columnOriginX
			trailing = 0
			width = geometry.columnWidth
			top = 0
			topInset = DetailStageLayout.contentTopInset(playerHeight: geometry.playerSize.height,
														 presentation: presentation)
			fadeTopInset = topInset
			horizontalInset = presentation == .stage ? VideoDetailLayoutMetrics.cinematicTextInset
				: geometry.playerOriginX - geometry.columnOriginX
			bottomSpacer = Self.spacer(bottomInset, hasPlaylist: hasPlaylist)
				+ (presentation == .hero ? containerHeight * 0.35 : 0)
			usesCoverSideRail = false
		}

		private static func spacer(_ bottom: CGFloat, hasPlaylist: Bool) -> CGFloat {
			bottom + VideoDetailLayoutMetrics.contentBottomPadding + (hasPlaylist ? 76 : 0)
		}

		func frame(in bounds: CGRect, rtl: Bool) -> CGRect {
			let leftInset = min(max(0, leading), bounds.width)
			let rightInset = min(max(0, trailing), max(0, bounds.width - leftInset))
			let available = max(0, bounds.width - leftInset - rightInset)
			let column = min(max(0, width ?? available), available)
			let y = min(max(0, top), bounds.height)
			if width != nil {
				return CGRect(x: rtl ? bounds.maxX - leftInset - column : bounds.minX + leftInset,
							  y: bounds.minY + y, width: column, height: bounds.height - y)
			}
			return CGRect(x: bounds.minX + leftInset, y: bounds.minY + y, width: column, height: bounds.height - y)
		}
	}

	struct Summary: Equatable {
		let bvid: String
		let cid: Int
		let upMid: Int
	}

	private let column = VideoDetailCollectionViewController()
	private let actionRail = VideoCoverActionRailView()
	private var layout: Layout?
	private var summary: Summary?
	private var summaryTask: Task<Void, Never>?
	private var visible = false
	private var detached = false
	private let loadSummary: @MainActor (Summary) async -> Void

	init(loadSummary: @escaping @MainActor (Summary) async -> Void = { request in
		_ = await VideoAISummaryStore.shared.load(bvid: request.bvid, cid: request.cid, upMid: request.upMid)
	}) {
		self.loadSummary = loadSummary
		super.init(nibName: nil, bundle: nil)
	}

	required init?(coder: NSCoder) { fatalError() }

	override func loadView() { view = VideoDetailColumnContainer() }

	override func viewDidLoad() {
		super.viewDidLoad()
		guard !detached else { return }
		let needsContainment = column.parent == nil
		if needsContainment { addChild(column) }
		view.addSubview(column.view)
		if needsContainment { column.didMove(toParent: self) }
		actionRail.isHidden = true
		view.addSubview(actionRail)
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		layoutColumn()
	}

	private func layoutColumn() {
		guard let layout else { return }
		let frame = layout.frame(in: view.bounds, rtl: view.effectiveUserInterfaceLayoutDirection == .rightToLeft)
		if column.view.frame != frame { column.view.frame = frame }
		if layout.usesCoverSideRail {
			let railRect = DuoCoverActionRailView.railFrame(in: view, safeArea: view.playerSafeInsets)
			if actionRail.frame != railRect { actionRail.frame = railRect }
		}
	}

	private func episodeRows(info: VideoInfo, cid: Int, horizontalInset: CGFloat) -> [UIKitVideoDetailHeaderRow] {
		var rows: [UIKitVideoDetailHeaderRow] = []
		if let pages = info.pages, pages.count > 1 {
			let activePage = pages.first(where: { $0.cid == cid }) ?? pages[0]
			let trimmed = activePage.part.trimmingCharacters(in: .whitespacesAndNewlines)
			rows.append(.partsBar(VideoEpisodeCardCell.Model(
				iconName: "list.number",
				sectionTitle: String(localized: "Parts"),
				progressBadge: "P\(activePage.page)/\(pages.count)",
				durationText: activePage.duration > 0 ? FormatUtils.duration(activePage.duration) : nil,
				currentItemTitle: trimmed.isEmpty ? "P\(activePage.page)" : trimmed,
				horizontalInset: horizontalInset
			)))
		}
		return rows
	}

	func suspendForBackground() {
		guard !detached, isViewLoaded else { return }
		column.suspendForBackground()
	}

	func update(layout: Layout, commentsPresented: Bool, immersive: Bool, summary: Summary?,
				scrollToTop: Int, rows: [UIKitVideoDetailHeaderRow], payload: UIKitVideoDetailHeaderPayload,
				related: UIKitVideoRelatedState, cover: CoverPresentation, actions: UIKitVideoDetailActions,
				onScroll: @escaping (CGFloat) -> Void, onHeroHeight: @escaping (CGFloat) -> Void,
				onSelect: @escaping (VideoRouteTarget) -> Void) {
		guard !detached else { return }
		loadViewIfNeeded()
		self.layout = layout
		layoutColumn()
		let covered = immersive || (layout.presentation == nil && commentsPresented)
		column.view.isHidden = immersive
		column.view.isUserInteractionEnabled = !covered
		column.view.accessibilityElementsHidden = covered
		let creatorModel: UIKitVideoCreatorActionsCell.Model? = rows.compactMap {
			if case .creatorActions(let model) = $0 { return model }
			return nil
		}.first
		let showRail = layout.usesCoverSideRail && !covered && creatorModel != nil
		actionRail.isHidden = !showRail
		actionRail.isUserInteractionEnabled = showRail
		actionRail.accessibilityElementsHidden = !showRail
		if showRail, let creatorModel {
			actionRail.configure(
				model: creatorModel,
				actions: actions,
				onCoinTap: { [weak self] sourceView in
					self?.column.presentCoinConfirmation(from: sourceView)
				},
				onShareTap: {
					guard let info = payload.info else { return }
					actions.onShare(info)
				}
			)
		} else {
			actionRail.reset()
		}
		var headerRows = rows
		if let info = payload.info {
			let bars = episodeRows(info: info, cid: payload.cid, horizontalInset: layout.horizontalInset)
			let comments = headerRows.firstIndex {
				if case .hotComments = $0 { return true }
				return false
			}
			headerRows.insert(contentsOf: bars, at: comments ?? headerRows.endIndex)
		}
		column.update(
			presentation: layout.presentation, onHeroHeight: onHeroHeight,
			topInset: layout.topInset, fadeTopInset: layout.fadeTopInset,
			bottomSpacer: layout.bottomSpacer, horizontalInset: layout.horizontalInset,
			scrollToTopTrigger: scrollToTop, headerRows: headerRows, headerPayload: payload,
			relatedState: related, coverPresentation: cover, onScrollOffset: onScroll,
			onSelectVideo: onSelect, actions: actions
		)
		if self.summary != summary {
			self.summary = summary
			summaryTask?.cancel()
			summaryTask = nil
			startSummaryIfNeeded()
		}
	}

	// Scroll-driven insets only. Rows, payload and callbacks stay as last updated.
	func applyGeometry(_ layout: Layout) {
		guard !detached, isViewLoaded, self.layout != nil else { return }
		self.layout = layout
		layoutColumn()
		column.applyGeometry(topInset: layout.topInset, fadeTopInset: layout.fadeTopInset, animated: false)
	}

	func setHasTranslucentBackdrop(_ translucent: Bool) {
		guard !detached, isViewLoaded else { return }
		column.setHasTranslucentBackdrop(translucent)
	}

	func setOnScrollSettled(_ handler: (() -> Void)?) {
		guard !detached, isViewLoaded else { return }
		column.onScrollSettled = handler
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		visible = true
		startSummaryIfNeeded()
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		stopSummary()
	}

	private func startSummaryIfNeeded() {
		guard visible, !detached, summaryTask == nil, let summary else { return }
		summaryTask = Task { @MainActor [loadSummary] in
			guard !Task.isCancelled else { return }
			await loadSummary(summary)
		}
	}

	private func stopSummary() {
		visible = false
		summaryTask?.cancel()
		summaryTask = nil
	}

	func detach() {
		guard !detached else { return }
		detached = true
		stopSummary()
		summary = nil
		layout = nil
		actionRail.reset()
		actionRail.isHidden = true
		guard column.parent === self else { return }
		column.willMove(toParent: nil)
		column.detach()
		column.viewIfLoaded?.removeFromSuperview()
		column.removeFromParent()
	}
}

enum VideoDetailRouteTargetFactory {
	static func relatedTarget(for video: VideoCard) -> VideoRouteTarget {
		VideoRouteTarget.make(
			bvid: video.bvid,
			aid: nil,
			title: video.title,
			coverURL: video.pic,
			mobileCoverURL: video.mobileCoverURL,
			ownerName: video.owner.name,
			durationSeconds: video.duration,
			isPortraitHint: video.dimension?.isPortrait,
			aspectRatioHint: video.dimension?.effectiveAspectRatio
		) ?? VideoRouteTarget(videoID: .bvid(video.bvid))
	}

	static func ugcSeasonTarget(
		for episode: VideoInfo.UGCSeason.Episode,
		fallbackOwnerName: String
	) -> VideoRouteTarget {
		VideoRouteTarget.make(
			bvid: episode.bvid,
			aid: episode.aid > 0 ? episode.aid : nil,
			title: episode.displayTitle,
			coverURL: episode.coverURL ?? "",
			mobileCoverURL: nil,
			ownerName: fallbackOwnerName,
			durationSeconds: episode.durationSeconds ?? 0,
			isPortraitHint: episode.page?.dimension?.isPortrait,
			aspectRatioHint: episode.page?.dimension?.effectiveAspectRatio
		) ?? VideoRouteTarget(videoID: episode.videoID)
	}
}

extension PlaybackQueueContext {
	static func ugcSeason(
		_ season: VideoInfo.UGCSeason,
		info: VideoInfo,
		videoID: VideoID,
		currentCid: Int
	) -> PlaybackQueueContext? {
		let playableEpisodes = season.allEpisodes.filter { $0.aid > 0 && $0.cid > 0 }
		guard !playableEpisodes.isEmpty else { return nil }

		let pages = info.pages ?? []
		let expandCurrentPages = pages.count > 1
		var items: [PlaybackQueueItem] = []
		var expandedCurrentAid = false

		for episode in playableEpisodes {
			if episode.aid == info.aid, expandCurrentPages {
				if !expandedCurrentAid {
					expandedCurrentAid = true
					items.append(contentsOf: makeSeasonPartItems(
						season: season, info: info, pages: pages, videoID: videoID
					))
				}
			} else {
				items.append(makeSeasonEpisodeItem(
					season: season, episode: episode, info: info
				))
			}
		}

		guard items.count > 1 else { return nil }
		let selectedIndex = items.firstIndex(where: { $0.aid == info.aid && $0.cid == currentCid })
			?? items.firstIndex(where: { $0.aid == info.aid })
			?? 0
		return PlaybackQueueContext(
			kind: .ugcSeason(seasonId: season.id),
			items: items,
			currentIndex: selectedIndex,
			queueTitle: season.title.isEmpty ? nil : season.title
		)
	}

	private static func makeSeasonPartItems(
		season: VideoInfo.UGCSeason,
		info: VideoInfo,
		pages: [VideoInfo.VideoPage],
		videoID: VideoID
	) -> [PlaybackQueueItem] {
		let bvid = info.bvid.isEmpty ? nil : info.bvid
		let cover = info.pic.isEmpty ? season.cover : info.pic
		let totalParts = pages.count
		return pages.map { page in
			let artist = page.part.isEmpty ? info.owner.name : "P\(page.page) \(page.part)"
			let aspectRatioHint = page.dimension?.effectiveAspectRatio
				?? info.dimension?.effectiveAspectRatio
			let routeTarget = VideoRouteTarget(
				videoID: videoID,
				preview: PortraitPagingPreview(
					title: info.title,
					coverURL: info.pic,
					ownerName: info.owner.name,
					durationSeconds: page.duration,
					isPortraitHint: page.dimension?.isPortrait ?? info.dimension?.isPortrait,
					aspectRatioHint: aspectRatioHint
				),
				zoomSourceID: nil
			)
			return PlaybackQueueItem(
				id: "ugc-season-\(season.id)-\(info.aid)-\(page.cid)",
				aid: info.aid,
				cid: page.cid,
				bvid: bvid,
				title: info.title,
				artist: artist,
				coverURL: cover,
				duration: TimeInterval(page.duration),
				isPortraitHint: page.dimension?.isPortrait ?? info.dimension?.isPortrait,
				aspectRatioHint: aspectRatioHint,
				source: .ugc,
				originRoute: .videoDetail(routeTarget),
				originScreenRoute: .video(videoID),
				partIndex: page.page,
				partCount: totalParts,
				partTitle: page.part.isEmpty ? nil : page.part
			)
		}
	}

	private static func makeSeasonEpisodeItem(
		season: VideoInfo.UGCSeason,
		episode: VideoInfo.UGCSeason.Episode,
		info: VideoInfo
	) -> PlaybackQueueItem {
		let target = VideoDetailRouteTargetFactory.ugcSeasonTarget(
			for: episode,
			fallbackOwnerName: info.owner.name
		)
		let cover = episode.coverURL ?? season.cover ?? (info.pic.isEmpty ? nil : info.pic)
		return PlaybackQueueItem(
			id: "ugc-season-\(season.id)-\(episode.aid)-\(episode.cid)",
			aid: episode.aid,
			cid: episode.cid,
			bvid: episode.bvid,
			title: episode.displayTitle,
			artist: info.owner.name,
			coverURL: cover,
			duration: episode.durationSeconds.map(TimeInterval.init),
			isPortraitHint: episode.page?.dimension?.isPortrait,
			aspectRatioHint: episode.page?.dimension?.effectiveAspectRatio,
			source: .ugc,
			originRoute: .videoDetail(target),
			originScreenRoute: .video(episode.videoID)
		)
	}
}

extension VideoDetailViewModel {
	@discardableResult
	func performTripleCombo() async -> Bool {
		guard let aid = videoInfo?.aid else { return false }
		let current = actionStillCurrent(aid: aid)
		do {
			let result = try await VideoAPI.likeTriple(aid: aid)
			guard current() else { return false }
			let didLike = result.like == true
			let didCoin = result.coin == true
			let didFav = result.fav == true

			if didLike {
				if !isLiked {
					isLiked = true
					videoInfo?.stat.adjust(\.like, by: 1)
				}
				isDisliked = false
			}
			if didCoin {
				let addedCoins = max(1, result.multiply ?? maxCoins)
				let targetCoins = min(maxCoins, max(coinCount, addedCoins))
				let delta = max(0, targetCoins - max(0, coinCount))
				coinCount = targetCoins
				videoInfo?.stat.adjust(\.coin, by: delta)
			}
			if didFav {
				if !isFavorited {
					isFavorited = true
					videoInfo?.stat.adjust(\.favorite, by: 1)
				}
			}
			tripleComboCelebrationTick &+= 1
			showToast(String(localized: "Liked, Coined and Favorited"), style: .success)
			return true
		} catch {
			PlayerLog.log("[VideoDetailVM] triple combo failed: \(error)")
			guard current(), !error.isCancellation else { return false }
			if case let .apiError(code, message) = error {
				showToast(
					String(localized: "Triple combo failed (\(code)): \(message)"),
					style: .error
				)
			} else {
				showToast(String(localized: "Triple combo failed"), style: .error)
			}
			return false
		}
	}

	func stopPlaybackForLocalFilterExit() {
		invalidateRetainedScreenData()
		let player = PlayerViewModel.shared
		if let lease = playerLease {
			if player.miniPlayer.retainsOwnerLease(lease) {
				player.dismissMiniPlayer(matching: lease)
			}
			if player.isCurrentOwner(lease) {
				player.clearPlaybackQueue()
				_ = player.endOwnerPlayback(lease: lease)
			}
		} else if player.currentAid == videoInfo?.aid {
			player.clearPlaybackQueue()
			player.endCurrentOwnerPlayback()
		}
		clearPlayerLeaseAfterLocalFilterExit()
	}
}

enum VideoEpisodeDrawerDisplayMode: String, CaseIterable, Sendable {
	case list
	case grid

	static let storageKey = "videoDetail.episodeDrawerDisplayMode"

	var next: Self {
		self == .list ? .grid : .list
	}

	var toggleIconName: String {
		self == .list ? "square.grid.2x2" : "list.bullet"
	}

	static func partGridColumnCount(pages: [VideoInfo.VideoPage], isRegularWidth: Bool) -> Int {
		let hasLongSubtitle = pages.contains { page in
			let trimmed = page.part.trimmingCharacters(in: .whitespacesAndNewlines)
			return trimmed.count > 4
		}
		if isRegularWidth {
			return hasLongSubtitle ? 3 : 5
		}
		return hasLongSubtitle ? 2 : 4
	}

	static func matchesPart(_ page: VideoInfo.VideoPage, query: String) -> Bool {
		let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty else { return true }
		let code = "P\(page.page)"
		return code.localizedStandardContains(trimmed)
			|| "\(page.page)".localizedStandardContains(trimmed)
			|| page.part.localizedStandardContains(trimmed)
	}

	static func matchesSeasonEpisode(
		_ episode: VideoInfo.UGCSeason.Episode,
		index: Int,
		query: String
	) -> Bool {
		let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty else { return true }
		let code = "EP\(index)"
		return code.localizedStandardContains(trimmed)
			|| "\(index)".localizedStandardContains(trimmed)
			|| episode.displayTitle.localizedStandardContains(trimmed)
	}
}

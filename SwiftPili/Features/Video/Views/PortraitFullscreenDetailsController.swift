import Observation
import UIKit

@MainActor
final class PortraitFullscreenDetailsController: UINavigationController, UIKitCollectionControllable {
	typealias State = PortraitDetailsPageState

	@MainActor @Observable
	fileprivate final class Inputs {
		var summaryEnabled = false
		var followingMID: Int?
		var pickedPart: (aid: Int, cid: Int, token: UUID)?
	}

	private let inputs = Inputs()
	private let page = PortraitDetailsPageController()
	let summaries: VideoAISummaryStore
	private let account = AccountManager.shared.identityRevision
	private var hostActive = true
	private let links = ContentLinkLifetime()
	private let feedback = PortraitFullscreenDetailsLinkFeedback()
	private var videoID: String?
	private var chapterSource: PlayerViewModel.ChapterSource?
	private var summaryKey: String?
	private var summaryTask: Task<Void, Never>?
	private var linkContext: ContentLinkContext?
	private var openExternal: ((URL) -> Void)?
	private var onClose: (() -> Void)?
	private var observing = false
	private var closed = false
	private(set) var accent: UIColor = .biliAccent
	private(set) var border: UIColor = .separator
	private var animated = false
	private(set) var request: PortraitDetailsRequest
	private(set) var state: State?
	private(set) var mode: VideoEpisodeDrawerDisplayMode = .list
	private(set) var onMode: ((VideoEpisodeDrawerDisplayMode) -> Void)?
	let childSheet = PageNavigationSheet()
	var childDestination: (aid: Int, destination: Destination)?
	var childRevision = 0

	init(request: PortraitDetailsRequest, summaries: VideoAISummaryStore = .shared) {
		self.request = request
		self.summaries = summaries
		super.init(navigationBarClass: nil, toolbarClass: nil)
		setViewControllers([page], animated: false)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	var isCurrent: Bool {
		!closed && hostActive && account == AccountManager.shared.identityRevision && request.isRouteActive()
	}

	var summaryEnabled: Bool { inputs.summaryEnabled && isCurrent }

	private var chapters: [VideoChapter] {
		let player = PlayerViewModel.shared
		guard let lease = request.model.playerLease, let info = request.model.videoInfo,
			  player.currentAid == info.aid, player.currentCid == (request.model.currentCid ?? info.cid) else { return [] }
		return State.ownedChapters(lease: lease, current: player.currentOwnerLease, chapters: player.videoChapters)
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		guard !closed, hostActive != environment.isActive else { return }
		hostActive = environment.isActive
		if !hostActive {
			stopPresentations()
		} else if observing {
			render()
		}
	}

	func update(request: PortraitDetailsRequest, summaryEnabled: Bool, mode: VideoEpisodeDrawerDisplayMode,
				style: UIUserInterfaceStyle, tint: UIColor?, accent: UIColor, border: UIColor = .separator, animated: Bool,
				linkContext: ContentLinkContext?, openExternal: @escaping (URL) -> Void,
				onMode: @escaping (VideoEpisodeDrawerDisplayMode) -> Void,
				onClose: @escaping () -> Void) {
		guard !closed else { return }
		guard self.request.model === request.model, self.request.coordinator === request.coordinator else {
			tearDown()
			return
		}
		if self.linkContext?.stateKey != linkContext?.stateKey { cancelLinks() }
		self.request = request
		self.linkContext = linkContext
		self.openExternal = openExternal
		self.onMode = onMode
		self.onClose = onClose
		self.mode = mode
		self.animated = animated
		self.accent = accent
		self.border = border
		overrideUserInterfaceStyle = style
		view.tintColor = tint
		if inputs.summaryEnabled != summaryEnabled { inputs.summaryEnabled = summaryEnabled }
		if observing { render() } else { observe() }
	}

	private func observe() {
		guard !closed else { return }
		observing = true
		let model = request.model
		let snapshot = withObservationTracking {
			_ = model.toast
			_ = isCurrent
			_ = request.coordinator.contentLinks.presentation
			_ = linkContext?.isCurrent()
			let info = model.videoInfo
			let cid = model.currentCid ?? info?.cid ?? 0
			let enabled = inputs.summaryEnabled
			let chapters = self.chapters
			chapterSource = chapters.isEmpty ? nil : PlayerViewModel.shared.chapterSource
			return info.map { info in
				let summary = enabled ? summaries.summary(bvid: info.bvid, cid: cid) : nil
				return State(info: info, model: model, chapters: chapters, summaryCount: summary?.outline.count,
							 followPending: inputs.followingMID == info.owner.mid, pickedCid: pickedCid)
			}
		} onChange: { [weak self] in
			Task { @MainActor in self?.observe() }
		}
		state = snapshot
		render()
	}

	private func loadSummary() {
		let model = request.model
		let cid = model.currentCid ?? model.videoInfo?.cid ?? 0
		let key = summaryEnabled ? model.videoInfo.map { VideoAISummaryStore.cacheKey(bvid: $0.bvid, cid: cid) } : nil
		guard key != summaryKey else { return }
		summaryTask?.cancel()
		summaryTask = nil
		summaryKey = key
		guard let key, let info = model.videoInfo else { return }
		summaryTask = Task { [weak self, summaries] in
			guard !Task.isCancelled, self?.summaryKey == key, self?.summaryEnabled == true,
				  model.videoInfo?.bvid == info.bvid, (model.currentCid ?? info.cid) == cid else { return }
			_ = await summaries.load(bvid: info.bvid, cid: cid, upMid: info.owner.mid)
		}
	}

	private func render() {
		let bvid = request.model.videoInfo?.bvid
		if bvid != videoID {
			videoID = bvid
			stopPresentations()
		}
		if !isCurrent { stopPresentations() }
		loadSummary()
		page.update(state: state, toast: request.model.toast, accent: accent, animated: animated) { [weak self] action in
			self?.handle(action)
		}
		updateChild()
		let controller = request.coordinator.contentLinks
		if linkContext?.isCurrent() == false { cancelLinks() }
		feedback.update(controller: controller, scope: links.id, host: page, animated: animated)
	}

	private func stopPresentations() {
		summaryTask?.cancel()
		summaryTask = nil
		summaryKey = nil
		childSheet.dismiss(animated: false)
		cancelLinks()
	}

	func cancelLinks() {
		links.invalidate()
		request.coordinator.contentLinks.cancel(lifetimeID: links.id)
		feedback.reset()
	}

	func tearDown() {
		guard !closed else { return }
		closed = true
		stopPresentations()
		page.tearDown()
		state = nil
		linkContext = nil
		openExternal = nil
		onMode = nil
		onClose = nil
	}

	func close() {
		let callback = onClose
		tearDown()
		callback?()
	}

	func handle(_ action: State.Action) {
		let model = request.model
		guard isCurrent, state?.info.aid == model.videoInfo?.aid, state?.info.bvid == model.videoInfo?.bvid else {
			if case .done = action { close() }
			return
		}
		switch action {
		case .done: close()
		case .standardView:
			close()
			request.onCollapseToStandardView()
		case .summary:
			presentChild(.summary(VideoDetailAISummarySession(store: summaries)))
		case .parts: presentChild(.parts)
		case .season:
			if let id = model.videoInfo?.ugcSeason?.id { presentChild(.season(id)) }
		case .music(let tag, let source):
			guard let destination = model.musicDestination(for: tag, source: source) else { return }
			request.coordinator.contentLinks.cancel()
			presentChild(.music(destination))
		case .user(let mid):
			if mid > 0 { navigate(.userSpace(mid)) }
		case .search(let keyword): navigate(.search(.all, keyword: keyword))
		case .url(let url): open(url)
		case .related(let video):
			let target = VideoDetailRouteTargetFactory.relatedTarget(for: video).withoutZoom
			close()
			if PlayerViewModel.shared.isFullscreen { PlayerViewModel.shared.exitFullscreen() }
			_ = request.coordinator.navigateToVideo(target)
		case .chapter(let chapter):
			let player = PlayerViewModel.shared
			guard chapterSource == player.chapterSource, state?.chapters.contains(chapter) == true,
				  chapters.contains(chapter), player.jumpToChapter(chapter) else { return }
			UIImpactFeedbackGenerator(style: .light).impactOccurred()
			close()
		case .follow:
			guard inputs.followingMID == nil, model.isFollowingUp != nil, let mid = model.videoInfo?.owner.mid else { return }
			inputs.followingMID = mid
			Task { [weak self] in
				defer { self?.inputs.followingMID = nil }
				guard self?.isCurrent == true, model.videoInfo?.owner.mid == mid else { return }
				await model.toggleFollowUp()
				if self?.isCurrent == true, model.videoInfo?.owner.mid == mid { self?.request.onSyncContext() }
			}
		case .copyID(let value): copy(value, message: String(localized: "Copied"))
		case .copyDescription(let value): copy(value, message: String(localized: "Description copied"))
		}
	}

	private func copy(_ text: String, message: String) {
		UIPasteboard.general.string = text
		UIImpactFeedbackGenerator(style: .light).impactOccurred()
		request.model.showToast(message, style: .success)
	}

	private func seek(to seconds: TimeInterval) {
		let player = PlayerViewModel.shared
		UIImpactFeedbackGenerator(style: .light).impactOccurred()
		player.seek(to: seconds)
		if !player.isPlaying { player.play() }
	}

	private func open(_ url: URL) {
		guard linkContext?.isCurrent() != false, childSheet.root == nil else { return }
		cancelLinks()
		if let seconds = EmoteText.seekSeconds(from: url) {
			let player = PlayerViewModel.shared
			if player.mode.isSeekable, player.currentURL != nil, player.duration <= 0 || seconds <= player.duration {
				seek(to: seconds)
			}
			close()
		} else if BiliURLParser.handlesContent(url) {
			let coordinator = request.coordinator
			let bvid = request.model.videoInfo?.bvid
			let local = links.capture().guarded { [weak self] in
				self?.isCurrent == true && self?.request.model.videoInfo?.bvid == bvid
			}
			let context = linkContext?.joining(local, presentsFeedback: true) ?? local
			guard let origin = coordinator.contentLinkOrigin(context) else { return }
			coordinator.contentLinks.open(url, context: origin) { [weak self] route in
				guard let self, isCurrent else { return }
				origin.beforeNavigate()
				navigate(route)
			}
		} else {
			openExternal?(url)
		}
	}

	private func navigate(_ route: Route) {
		close()
		request.onNavigateRoute(route)
	}

	var pickedCid: Int? {
		guard let picked = inputs.pickedPart, picked.aid == request.model.videoInfo?.aid else { return nil }
		return picked.cid
	}

	func switchPart(_ part: VideoInfo.VideoPage) {
		let model = request.model
		guard isCurrent, let info = model.videoInfo, let page = info.pages?.first(where: { $0.cid == part.cid }),
			  page.cid != (pickedCid ?? model.currentCid) else { return }
		UISelectionFeedbackGenerator().selectionChanged()
		let token = UUID()
		inputs.pickedPart = (info.aid, page.cid, token)
		Task { [weak self] in
			defer { if self?.inputs.pickedPart?.token == token { self?.inputs.pickedPart = nil } }
			guard self?.isCurrent == true, self?.inputs.pickedPart?.token == token,
				  model.videoInfo?.aid == info.aid else { return }
			await model.switchPage(page)
		}
	}
}

import Observation
import UIKit

struct BangumiPreviewAccount: Hashable {
	let session: UUID
	let revision: UInt64

	@MainActor static var current: Self {
		Self(session: AuthManager.shared.sessionGeneration, revision: AccountManager.shared.identityRevision)
	}

	func forward(_ item: ImagePreviewItem, current: Self, show: (ImagePreviewItem) -> Void) {
		guard self == current, item.urls.indices.contains(item.index) else { return }
		show(item)
	}
}

struct BangumiEpisodeTicket: Equatable {
	private let id = UUID()
	let season: Int
	let source: ObjectIdentifier

	func accepts(_ current: Self?, season: Int, source: AnyObject, active: Bool) -> Bool {
		active && self == current && self.season == season && self.source == ObjectIdentifier(source)
	}
}

@MainActor
final class BangumiEpisodePresenter: NSObject, UIAdaptivePresentationControllerDelegate {
	typealias Host = BangumiRouteLifecycle.Host

	func navigation(coordinator: AppCoordinator, originalSeason: Int, position: PlayerRoutePosition?,
					season: Int, model: BangumiViewModel, canDownload: Bool) -> PlayerPageNavigationActions {
		let current: @MainActor () -> Bool = { [weak self, weak model] in
			guard let model, let client = self?.host?.client, client.source === model else { return false }
			return coordinator.isActivePlayerRoute(.bangumi(originalSeason), position: position)
		}
		return PlayerPageNavigationActions(
			onBack: { if current() { coordinator.goBack() } },
			onHome: { if current() { coordinator.goHome() } },
			onDownload: canDownload ? { [weak self, weak model] in
				guard current(), let model, let self,
					  self.host?.client?.readActivation().seasonId == season else { return }
				self.requestDownload(season: season, source: model)
			} : nil,
			onReport: nil, pageOwnsInlineNavigation: true
		)
	}

	func lifecycle(
		model: BangumiViewModel, coordinator: AppCoordinator, position: PlayerRoutePosition?,
		originalSeason: Int, season: Int, history: BangumiHistoryEpisode?,
		onPick: @escaping @MainActor () -> Void
	) -> BangumiRouteLifecycle {
		let player = PlayerViewModel.shared
		let active: @MainActor () -> Bool = {
			coordinator.isActivePlayerRoute(.bangumi(originalSeason), position: position)
		}
		let syncMiniPlayer: @MainActor () -> Void = {
			if season != originalSeason {
				model.syncMiniPlayerSessionIfActive(lease: model.playerLease)
			}
		}
		return BangumiRouteLifecycle(
			source: model,
			readActivation: { .init(isActive: active(), seasonId: season, historyEpisode: history) },
			readAccount: { AnyHashable(BangumiPreviewAccount.current) },
			onAccount: {
				if model.commentComposer.account != AuthManager.shared.sessionGeneration {
					model.commentComposer.resetSource()
				}
			},
			onDepart: {
				syncMiniPlayer()
				model.revokeLoadForRouteDeparture()
				player.pauseForRouteDeparture(lease: model.playerLease)
			},
			onActivate: {
				guard active() else { return }
				player.endForeignOwnerForRouteActivation(incomingOwner: PlayerViewModel.pgcOwner(season))
				let offlineStart = coordinator.offlineHandoff.takeStart(for: .bangumi(season), position: position)
				await model.load(seasonId: season, historyEpisode: history, offlineStart: offlineStart)
			},
			onDisappearAction: {
				syncMiniPlayer()
				model.releasePlayback()
			},
			feedbackModel: model, episodePresenter: self,
			onEpisode: { [weak self] episode in
				guard episode.id != model.selectedEpisodeId else { return }
				onPick()
				self?.perform(.select(episode), season: season, source: model)
			},
			playback: BangumiPlayerSync(
				source: model,
				read: {
					.init(currentCid: player.currentCid, isFullscreen: player.isFullscreen,
						  danmakuSendFailure: player.fullscreenVODDanmakuSendFailure,
						  commentSourceRevision: model.commentSourceRevision)
				},
				onSync: {
					guard active() else { return }
					model.syncWithActivePlayerIfNeeded()
				},
				onDanmakuFailure: {
					guard !player.isFullscreen,
						  let message = player.takeFullscreenDanmakuFailure(ownerLease: model.playerLease)
					else { return }
					model.showToast(message, style: .error)
				},
				onCommentSourceChanged: { [weak self] in
					model.commentComposer.collapse()
					self?.resetComments(changingSeason: false)
				}
			)
		)
	}

	private weak var host: Host?
	enum SeasonAction {
		case retry, follow, unfollow, status(BangumiFollowStatus)
		case resume(Int), select(PGCSeasonInfo.Episode)
	}

	func perform(_ action: SeasonAction, season: Int, source: BangumiViewModel) {
		guard let host, host.client?.source === source else { return }
		let account = BangumiPreviewAccount.current
		Task { [weak self, weak host, weak source] in
			guard let host, self?.host === host, let source, let client = host.client,
				  client.source === source, account == .current else { return }
			let route = client.readActivation()
			guard route.isActive, route.seasonId == season else { return }
			if case .retry = action {
				await source.load(seasonId: season, historyEpisode: route.historyEpisode)
				return
			}
			guard source.season?.seasonId == season else { return }
			switch action {
			case .retry: break
			case .follow: await source.followCurrentSeason()
			case .unfollow: await source.unfollowCurrentSeason()
			case .status(let status): await source.setFollowStatus(status)
			case .resume(let id):
				guard source.showContinueBanner, source.resumeEpisode?.id == id else { return }
				await source.resumeFromLastEpisode()
			case .select(let episode):
				guard let current = source.allEpisodes.first(where: { $0.id == episode.id }) else { return }
				await source.selectEpisode(current)
			}
		}
	}
	private let preview = CommentPagePreview()
	let comments = CommentZoomPresentation()
	let replies = InlineCommentReplyState()
	private let commentLinkLifetime = ContentLinkLifetime()

	func openComments(for model: BangumiViewModel) {
		guard host?.client?.feedbackModel === model else { return }
		openComments()
		model.recoverInitialCommentsIfNeeded()
	}

	func closeComments(for model: BangumiViewModel) {
		guard let host, host.client?.feedbackModel === model else { return }
		// Compact dismissal owns focus cleanup, including interactive cancellation.
		if host.drawer == nil { model.commentComposer.collapse() }
		closeComments()
	}

	func openComments() {
		comments.cancelPendingAction()
		comments.isPresented = true
		replies.adaptPresentation(isInline: true)
	}

	func closeComments() {
		comments.cancelPendingAction()
		if comments.isPresented {
			replies.presentation.cancelPendingAction()
			comments.isPresented = false
		} else {
			replies.close()
		}
	}

	func commentsDismissed() {
		guard !comments.isPresented else { return }
		replies.reset()
	}

	func openThread(_ target: CommentThreadTarget) {
		comments.cancelPendingAction()
		commentLinkLifetime.invalidate()
		replies.open(target, presentInline: true)
	}

	func closeThread() {
		comments.cancelPendingAction()
		replies.close()
	}

	func resetComments(changingSeason: Bool) {
		if changingSeason { comments.isPresented = false }
		guard replies.target != nil || replies.presentation.isPresented else { return }
		comments.cancelPendingAction()
		commentLinkLifetime.invalidate()
		replies.reset()
	}

	func showPreview(_ item: ImagePreviewItem, source: BangumiViewModel, account: BangumiPreviewAccount) {
		guard let host, let client = host.client, client.source === source,
			  client.readActivation().isActive else { return }
		account.forward(item, current: .current) { preview.show($0, from: host) }
	}

	func dismissPreview(from host: Host) {
		if self.host === host { preview.dismiss() }
	}
	private var ticket: BangumiEpisodeTicket?
	private var navigation: UINavigationController?
	private var download: BatchDownloadSession?
	@Observable @MainActor
	final class Requests {
		private(set) var presentation: BatchDownloadPresentation?
		@ObservationIgnored private var token: UUID?
		@ObservationIgnored private var account = AuthManager.shared.sessionGeneration
		@ObservationIgnored private var identity = AccountManager.shared.identityRevision

		func begin() -> UUID {
			clear()
			let id = UUID()
			token = id
			account = AuthManager.shared.sessionGeneration
			identity = AccountManager.shared.identityRevision
			return id
		}

		func accepts(_ id: UUID) -> Bool {
			token == id && account == AuthManager.shared.sessionGeneration
				&& identity == AccountManager.shared.identityRevision
		}

		func publish(_ request: BatchDownloadPresentation, for id: UUID) {
			guard accepts(id), presentation == nil else { return }
			presentation = request
		}

		func matches(_ id: UUID) -> Bool {
			guard let token else { return false }
			return presentation?.id == id && accepts(token)
		}

		func clear() {
			token = nil
			if presentation != nil { presentation = nil }
		}
	}

	let requests = Requests()
	private var qualityTask: Task<Void, Never>?

	func bind(_ host: Host, client: BangumiRouteLifecycle) {
		if self.host !== host { cancel() }
		self.host = host
		guard let ticket else { return }
		guard current(ticket) != nil else { cancel(); return }
		guard let navigation, !navigation.isBeingDismissed, download == nil else { return }
		update(navigation, ticket: ticket)
	}

	func unbind(_ host: Host) {
		guard self.host === host else { return }
		cancel()
		self.host = nil
	}

	func cancel(from host: Host) {
		if self.host === host { cancel() }
	}

	func cancel() {
		preview.dismiss()
		let old = navigation
		qualityTask?.cancel()
		qualityTask = nil
		requests.clear()
		download?.tearDown()
		download = nil
		navigation = nil
		ticket = nil
		(old?.viewControllers.first as? BangumiEpisodePageController)?.tearDown()
		if let old, old.presentingViewController != nil, !old.isBeingDismissed {
			old.dismiss(animated: true) { [weak self] in self?.host?.presentFeedback() }
		}
	}

	private func current(_ key: BangumiEpisodeTicket) -> BangumiRouteLifecycle? {
		guard let client = host?.client, let model = client.feedbackModel,
			  model.season?.seasonId == key.season else { return nil }
		let route = client.readActivation()
		return key.accepts(ticket, season: route.seasonId, source: model, active: route.isActive) ? client : nil
	}

	enum SheetContent { case episodes, downloads }

	static func configureSheet(_ nav: UINavigationController, idiom: UIUserInterfaceIdiom,
							   width: UIUserInterfaceSizeClass, content: SheetContent = .episodes) {
		let form = idiom == .pad && width == .regular
		nav.modalPresentationStyle = form ? .formSheet : .pageSheet
		nav.configureReadingSheetBehavior(regular: form, undimmedAtMedium: false,
										  scrollingExpands: content == .downloads)
		if !form, let sheet = nav.sheetPresentationController {
			sheet.detents = [.medium(), .large()]
		}
	}

	func requestDownload(season id: Int, source: BangumiViewModel) {
		guard navigation == nil, let season = source.season, season.seasonId == id,
			  host?.client?.feedbackModel === source, let route = host?.client?.readActivation(),
			  route.isActive, route.seasonId == id else { return }
		let items = BatchDownloadSelectionState.items(from: season)
		guard let probe = items.first(where: { $0.epId == source.selectedEpisodeId }) ?? items.first else { return }
		cancel()
		let key = BangumiEpisodeTicket(season: id, source: ObjectIdentifier(source))
		ticket = key
		let token = requests.begin()
		let title = season.title.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Anime")
		if !DownloadManager.shared.hasImmediateQualityList(aid: probe.aid, cid: probe.cid) {
			source.showToast(String(localized: "Preparing…"), style: .progress)
		}
		qualityTask = Task { [weak self, weak source] in
			guard !Task.isCancelled else { return }
			let result: Result<[DownloadQualityOption], Error>
			do {
				result = .success(try await DownloadManager.shared.availableQualities(
					aid: probe.aid, cid: probe.cid, epId: probe.epId))
			} catch {
				result = .failure(error)
			}
			guard !Task.isCancelled, let self, self.ticket == key else { return }
			self.qualityTask = nil
			guard self.requests.accepts(token), let source, self.current(key)?.feedbackModel === source else {
				self.cancel()
				return
			}
			switch result {
			case .success(let qualities):
				self.requests.publish(.init(title: title, items: items, qualities: qualities,
											initialSelectedID: probe.id), for: token)
			case .failure(let error):
				self.cancel()
				source.showToast(error.localizedDescription, style: .error)
			}
		}
	}

	func closeDownload(_ id: UUID) {
		guard requests.presentation?.id == id else { return }
		cancel()
	}

	func showDownload(_ id: UUID, inputs: BatchDownloadSession.Inputs) {
		guard let request = requests.presentation, request.id == id else { return }
		guard requests.matches(id), let key = ticket, let source = current(key)?.feedbackModel else {
			DispatchQueue.main.async { [weak self] in self?.closeDownload(id) }
			return
		}
		if navigation == nil {
			guard let host, let window = host.viewIfLoaded?.window, host.presentedViewController == nil else {
				DispatchQueue.main.async { [weak self] in self?.closeDownload(id) }
				return
			}
			let session = BatchDownloadSession()
			let nav = session.navigation
			let traits = window.traitCollection
			nav.overrideUserInterfaceStyle = host.traitCollection.userInterfaceStyle
			Self.configureSheet(nav, idiom: traits.userInterfaceIdiom,
								width: traits.horizontalSizeClass, content: .downloads)
			nav.presentationController?.delegate = self
			navigation = nav
			download = session
		}
		guard let download, let nav = navigation, !nav.isBeingDismissed else { return }
		download.update(request, inputs: inputs, isCurrent: { [weak self] in
			self?.requests.matches(id) == true && self?.current(key) != nil
		}, onEnqueued: { [weak source] count in
			source?.showToast(String(format: String(localized: "Added %lld downloads"), count),
							  style: .progress)
		}, onCancel: { [weak self] in
			self?.closeDownload(id)
		})
		if nav.presentingViewController == nil {
			host?.present(nav, animated: true)
			if nav.presentingViewController == nil { cancel() }
		}
	}

	func open(season: Int, source: BangumiViewModel) {
		guard navigation == nil, let host, host.viewIfLoaded?.window != nil,
			  host.presentedViewController == nil else { return }
		cancel()
		let key = BangumiEpisodeTicket(season: season, source: ObjectIdentifier(source))
		ticket = key
		guard current(key) != nil else { ticket = nil; return }
		let nav = UINavigationController(rootViewController: BangumiEpisodePageController())
		navigation = nav
		let traits = host.view.window?.traitCollection ?? host.traitCollection
		nav.overrideUserInterfaceStyle = host.traitCollection.userInterfaceStyle
		Self.configureSheet(nav, idiom: traits.userInterfaceIdiom, width: traits.horizontalSizeClass)
		nav.presentationController?.delegate = self
		nav.view.tintColor = AccentStore.shared.contentTint.map { UIColor($0) }
		update(nav, ticket: key)
		guard navigation === nav else { return }
		host.present(nav, animated: true)
		if nav.presentingViewController == nil { cancel() }
	}

	private func update(_ nav: UINavigationController, ticket key: BangumiEpisodeTicket) {
		guard let model = current(key)?.feedbackModel, let season = model.season,
			  let page = nav.viewControllers.first as? BangumiEpisodePageController,
			  let state = BangumiEpisodePageState(mainEpisodes: season.episodes ?? [],
				  extraSections: model.extraSections, selectedEpisodeId: model.selectedEpisodeId)
		else { cancel(); return }
		let storage = VideoEpisodeDrawerDisplayMode.storageKey
		let raw = UserDefaults.standard.string(forKey: storage) ?? ""
		page.update(state: state, mode: VideoEpisodeDrawerDisplayMode(rawValue: raw) ?? .list,
					canDownload: !BatchDownloadSelectionState.items(from: season).isEmpty,
					onMode: { UserDefaults.standard.set($0.rawValue, forKey: storage) },
					onFinish: { [weak self] result in self?.finish(result, key: key) })
	}

	private func finish(_ result: BangumiEpisodePageController.Result, key: BangumiEpisodeTicket) {
		guard ticket == key, let nav = navigation, !nav.isBeingDismissed else { return }
		nav.dismiss(animated: true) { [weak self] in
			guard let self, self.ticket == key else { return }
			let client = self.current(key)
			self.navigation = nil
			self.ticket = nil
			if case .download = result, let source = client?.feedbackModel {
				self.requestDownload(season: key.season, source: source)
			}
			self.host?.presentFeedback()
		}
		if case .select(let episode) = result { current(key)?.onEpisode(episode) }
	}

	func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
		guard presentationController.presentedViewController === navigation else { return }
		cancel()
		host?.presentFeedback()
	}
}

@MainActor
final class BangumiEpisodePageRow: UIView {
	private let bar = UIKitVideoDockedEpisodeBarCell(frame: .zero)
	private let download = UIButton(type: .system)
	private var onBatchDownload: (() -> Void)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		let host = UIView()
		host.addSubview(bar)
		bar.translatesAutoresizingMaskIntoConstraints = false
		let row = UIStackView(arrangedSubviews: [host, download])
		row.spacing = AppSpacing.s
		row.translatesAutoresizingMaskIntoConstraints = false
		addSubview(row)
		NSLayoutConstraint.activate([
			row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
			row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
			bar.leadingAnchor.constraint(equalTo: host.leadingAnchor), bar.trailingAnchor.constraint(equalTo: host.trailingAnchor),
			bar.topAnchor.constraint(equalTo: host.topAnchor), bar.bottomAnchor.constraint(equalTo: host.bottomAnchor),
			download.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.32),
		])
		var config = UIButton.Configuration.plain()
		config.image = UIImage(systemName: "arrow.down.circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold))
		config.imagePlacement = .top
		config.imagePadding = 3
		config.title = String(localized: "Download")
		config.titleLineBreakMode = .byTruncatingTail
		config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
			var result = attributes
			result.font = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .medium)
			return result
		}
		config.contentInsets = .init(top: 0, leading: 12, bottom: 0, trailing: 12)
		config.cornerStyle = .fixed
		config.background.cornerRadius = AppRadius.card
		config.background.backgroundColor = UIColor(AppFill.card)
		config.background.strokeWidth = AppStroke.hairlineWidth
		config.background.strokeColor = UIColor { traits in
			UIColor(AppStroke.cardBorder(for: traits.userInterfaceStyle == .dark ? .dark : .light))
		}
		download.configuration = config
		download.accessibilityIdentifier = "bangumi.batchDownload"
		download.addAction(UIAction { [weak self] _ in self?.onBatchDownload?() }, for: .touchUpInside)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func configure(model: UIKitVideoDockedEpisodeBarCell.Model, onBatchDownload: (() -> Void)?, onOpen: @escaping () -> Void) {
		bar.configure(model: model, onTap: onOpen)
		self.onBatchDownload = onBatchDownload
		download.isHidden = onBatchDownload == nil
		download.tintColor = .biliAccent
	}

	override func sizeThatFits(_ size: CGSize) -> CGSize {
		let reserve = download.isHidden ? 0 : min(size.width * 0.32, download.intrinsicContentSize.width) + AppSpacing.s
		let height = bar.contentView.systemLayoutSizeFitting(
			CGSize(width: max(1, size.width - reserve), height: 0),
			withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
		).height
		return CGSize(width: size.width, height: ceil(max(height, download.isHidden ? 0 : download.intrinsicContentSize.height)))
	}

	func reset() {
		bar.prepareForReuse()
		onBatchDownload = nil
	}
}
